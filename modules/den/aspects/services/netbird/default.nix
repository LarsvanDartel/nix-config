# services.netbird — self-hosted NetBird control plane and reverse proxy on gaia.
{
  den,
  lib,
  ...
}: let
  inherit (den.lib.policy) pipe;

  # collect, not collectAll: every published app is x86_64. den reads these argument names; keep them.
  # deadnix: skip
  collectFrom = quirk: {host, ...}: [
    (pipe.from quirk [
      (pipe.collect (
        # deadnix: skip
        {host, ...}: true
      ))
    ])
  ];
in {
  # Payloads are `{host, ...}:`, never `{config, ...}:`; see docs/src/architecture.md#cross-host-data.
  den.quirks.tls-passthrough.description = "Hostname → mesh address and port that gaia hands its TLS connections to, unopened";
  den.policies.tls-passthrough = collectFrom "tls-passthrough";

  den.quirks.netbird-service.description = "Public reverse-proxy services (cosmos.services.netbird.services entries), published by the NetBird server";
  den.policies.netbird-service = collectFrom "netbird-service";

  den.quirks.netbird-proxy-reporter.description = "Mesh address of the host whose node-exporter reports netbird-proxy's mesh address, collected by services.netbird.proxy-target";
  den.policies.netbird-proxy-reporter = collectFrom "netbird-proxy-reporter";

  den.quirks.netbird-mesh-guest.description = "Mesh grants for setup-key guests (cosmos.services.netbird.mesh.guests entries), applied by the NetBird server";
  den.policies.netbird-mesh-guest = collectFrom "netbird-mesh-guest";

  den.aspects.services.netbird = {
    # Only the server collects: a fleet-wide collect would make each host's
    # evaluation pull in every other host's config.
    includes = with den.aspects.services; [nginx netbird.client den.policies.netbird-service den.policies.netbird-mesh-guest den.policies.tls-passthrough];

    scrape-target = {host, ...}: {
      job = "netbird";
      instance = host.name;
      port = 9090;
    };

    # Bracketed: it is only ever the host part of a URL.
    netbird-proxy-reporter = {host, ...}: "[${host.meshAddress6}]";

    # NetBird replaces auto-groups with the token's claim, so omitting netbird-users strips mesh access
    # on next login; gated apps add their groups the same way (_netbird-groups.nix).
    kanidm-provision = lib.recursiveUpdate (import ../_netbird-groups.nix "netbird-users") {
      groups.netbird-admin.members = ["lvdar"];

      # The client name is the audience management expects (oidcClientId).
      oauth2.netbird = {
        displayName = "NetBird";
        public = true;
        # Fragment-free (kanidm#3217); keep in sync with AUTH_REDIRECT_URI and AUTH_SILENT_REDIRECT_URI below.
        originUrl = [
          "https://netbird.lvdar.nl/callback"
          "https://netbird.lvdar.nl/silent-callback"
          # netbird-proxy bearer auth (HttpConfig.AuthCallbackURL).
          "https://netbird.lvdar.nl/api/reverse-proxy/callback"
          # CLI PKCE ports; keep in sync with PKCEAuthorizationFlow.RedirectURLs below.
          "http://localhost:53000/"
          "http://localhost:54000/"
        ];
        originLanding = "https://netbird.lvdar.nl";

        claimMaps.groups = {
          joinType = "array";
          valuesByGroup.netbird-admin = ["netbird-admin"];
        };
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      netbird-service,
      netbird-mesh-guest,
      tls-passthrough,
      ...
    }: let
      inherit (lib.options) mkOption mkEnableOption;
      inherit (lib.types) attrsOf bool enum listOf nullOr port str submodule;

      cfg = config.cosmos.services.netbird;
      inherit (cfg) mesh;

      mgmtPort = config.services.netbird.server.management.port;
      api = "http://127.0.0.1:${toString mgmtPort}/api";

      # Every published service is a label beneath it; `*.lvdar.nl` already resolves to this host.
      baseDomain = "lvdar.nl";
      oidcAuthority = "https://auth.lvdar.nl/oauth2/openid/netbird";
      oidcClientId = "netbird";
      oidcPath = "/oauth2/openid/netbird/.well-known/openid-configuration";

      # Loopback ports behind the SNI splitter on :443. Avoid 8080/8444 (netbird-proxy's health and
      # debug endpoints) and 9090 (management metrics).
      localTlsPort = 4443;
      proxyPort = 9444;

      tokenExpiryWarnDays = 21;

      # The reconciler only touches groups, policies and services carrying this prefix.
      managedPrefix = "nix-";
      ref = name:
        if name == "All"
        then name
        else managedPrefix + name;

      # Names only what the SNI splitter routes to nginx, never the wildcard; see docs/src/networking.md#the-mesh-and-publishing.
      edgeCert = "netbird-edge";
      edgeDomains = [cfg.domain] ++ lib.optional (cfg.oidc.idp.domain != null) cfg.oidc.idp.domain ++ lib.attrNames cfg.localVhosts;

      # Bouncer key is minted by cscli at runtime on this host, so it is not in sops.
      crowdsecKeyFile = "/var/lib/netbird-proxy/crowdsec-bouncer.key";
      proxyAddressDir = "/var/lib/netbird-proxy-address";

      portRange = submodule {
        options = {
          start = mkOption {type = port;};
          end = mkOption {type = port;};
        };
      };

      grant = description:
        submodule {
          options = {
            peers = mkOption {
              type = listOf str;
              inherit description;
            };
            protocol = mkOption {type = enum ["tcp" "udp"];};
            ports = mkOption {type = portRange;};
          };
        };

      policy = submodule {
        options = {
          description = mkOption {type = str;};
          sources = mkOption {
            type = listOf str;
            description = "Group names: keys of mesh.groups, guest groups, or NetBird's built-in All.";
          };
          destinations = mkOption {type = listOf str;};
          protocol = mkOption {
            type = enum ["all" "tcp" "udp" "icmp"];
            default = "all";
          };
          ports = mkOption {
            type = nullOr portRange;
            default = null;
          };
          bidirectional = mkOption {
            type = bool;
            default = false;
          };
        };
      };

      target = submodule {
        options = {
          peer = mkOption {
            type = str;
            description = "NetBird peer name, resolved to its id at reconcile time.";
          };
          port = mkOption {type = port;};
          protocol = mkOption {
            type = enum ["http" "https" "tcp" "udp" "tls"];
            default = "http";
          };
          path = mkOption {
            type = nullOr str;
            default = null;
            description = "Path prefix to match, for path-based routing.";
          };
        };
      };

      service = submodule ({
        name,
        config,
        ...
      }: {
        options = {
          domain = mkOption {
            type = str;
            default = "${name}.${baseDomain}";
            defaultText = "<name>.lvdar.nl";
          };
          mode = mkOption {
            type = enum ["http" "tcp" "udp" "tls"];
            default = "http";
            description = ''
              "http" proxies at L7 with a certificate and a CrowdSec check; the
              others are L4 passthrough and route on `listenPort` alone.
            '';
          };
          listenPort = mkOption {
            type = nullOr port;
            default = null;
            description = ''
              Public port for the L4 modes. A raw connection carries no hostname,
              so any name pointing at the edge reaches the service on this port.
            '';
          };
          enabled = mkOption {
            type = bool;
            default = true;
          };
          passHostHeader =
            mkEnableOption ''
              forwarding the client's Host header instead of the target's address.
              Off, apps build redirects and cookies for the peer's mesh address''
            // {
              default = config.mode == "http";
              defaultText = "mode == \"http\"";
            };
          targets = mkOption {type = listOf target;};
          crowdsec = mkOption {
            type = enum ["off" "observe" "enforce"];
            default = "enforce";
            description = "CrowdSec check per request; fails open without a local LAPI.";
          };
          bearerAuth = {
            enable =
              mkEnableOption "a NetBird identity check in front of this service"
              // {default = true;};
            groups = mkOption {
              type = listOf str;
              default = ["netbird-${name}"];
              defaultText = "[\"netbird-<name>\"]";
              description = ''
                NetBird user groups let through, filled from kanidm's `groups`
                claim; each needs a kanidm group whose claim map emits it. Not
                "All": that group holds peers, so nobody would pass.
              '';
            };
          };
        };
      });

      renderPolicy = name: p: let
        rule =
          {
            name = ref name;
            enabled = true;
            action = "accept";
            inherit (p) bidirectional protocol;
            sources = map ref p.sources;
            destinations = map ref p.destinations;
          }
          // lib.optionalAttrs (p.ports != null) (
            if p.ports.start == p.ports.end
            then {ports = [(toString p.ports.start)];}
            else {port_ranges = [{inherit (p.ports) start end;}];}
          );
      in {
        name = ref name;
        inherit (p) description;
        enabled = true;
        rules = [rule];
      };

      setupKeyGroups = map (n: "guest-${n}") (lib.attrNames mesh.guests);

      desired = pkgs.writeText "netbird-desired.json" (builtins.toJSON {
        prefix = managedPrefix;
        groups = lib.mapAttrs' (n: lib.nameValuePair (ref n)) mesh.groups;
        setupKeyGroups = map ref setupKeyGroups;
        # One rule per policy: NetBird silently keeps only a policy's first rule.
        policies = lib.mapAttrsToList renderPolicy mesh.policies;

        settings = {
          # peer_approval keeps approving a user for a gated page from admitting their devices.
          account = {
            jwt_groups_enabled = true;
            jwt_groups_claim_name = "groups";
            extra.peer_approval_enabled = true;
          };
          # `netbird expose` publishes ungated services from a peer CLI; fleet hosts only.
          peerExposeGroup =
            if mesh.groups ? fleet
            then ref "fleet"
            else null;
        };

        nameserver =
          if cfg.dnsPeers == []
          then null
          else {
            name = "${managedPrefix}resolver";
            description = "unbound on ${lib.concatStringsSep ", " cfg.dnsPeers}";
            peers = cfg.dnsPeers;
            # Same-host read; attrByPath, as this module must not require the unbound aspect.
            domains = [cfg.dnsDomain] ++ lib.attrNames (lib.attrByPath ["cosmos" "services" "unbound" "localRecords"] {} config);
          };

        services =
          lib.mapAttrsToList (name: s: {
            name = "${managedPrefix}${name}";
            inherit (s) domain mode enabled;
            listen_port = s.listenPort;
            pass_host_header = s.passHostHeader;
            targets =
              map (t:
                {
                  inherit (t) peer port protocol;
                  target_type = "peer";
                  enabled = true;
                }
                // lib.optionalAttrs (t.path != null) {inherit (t) path;})
              s.targets;
            access_restrictions.crowdsec_mode = s.crowdsec;
            # Must nest under `auth`: the API drops a top-level `bearer_auth`, publishing the service ungated.
            auth.bearer_auth = {
              enabled = s.bearerAuth.enable;
              distribution_groups = s.bearerAuth.groups;
            };
          })
          cfg.services;
      });

      apiScript = name: file: env:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = with pkgs; [curl jq coreutils gnused];
          runtimeEnv = {NETBIRD_API = api;} // env;
          text = builtins.readFile ./_api.sh + builtins.readFile file;
        };

      apiUnit = description: exec: {
        inherit description;
        after = ["netbird-management.service"];
        wants = ["netbird-management.service"];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe exec;
          LoadCredential = ["api-token:${config.sops.secrets."netbird/api-token".path}"];
        };
      };

      reportProxyAddress = pkgs.writeShellApplication {
        name = "netbird-proxy-address";
        runtimeInputs = with pkgs; [sqlite coreutils];
        text = ''
          # Embedded proxy peers are hidden from the API; since management 0.83 liveness is peer_connections.instance_id.
          # Newest session wins: a dead proxy's ephemeral peer can stay marked connected indefinitely.
          addr="$(sqlite3 -readonly -cmd '.timeout 10000' \
            'file:/var/lib/netbird-mgmt/data/store.db?mode=ro' \
            "SELECT trim(p.ip, '\"') FROM peers p JOIN peer_connections c ON c.peer_id = p.id
             WHERE p.proxy_meta_embedded = 1 AND p.proxy_meta_cluster = '${baseDomain}' AND c.instance_id IS NOT NULL
             ORDER BY c.session_started_at DESC LIMIT 1")"

          cd ${proxyAddressDir}
          if [[ -z $addr ]]; then
            echo "no connected netbird-proxy peer"
            rm -f proxy.prom
            exit 0
          fi

          printf '# HELP netbird_proxy_peer_info The mesh address netbird-proxy dials upstreams from.\n# TYPE netbird_proxy_peer_info gauge\nnetbird_proxy_peer_info{address="%s"} 1\n' "$addr" >proxy.prom.tmp
          mv proxy.prom.tmp proxy.prom
        '';
      };

      edgeVhost = {
        locations ? {},
        extraConfig ? "",
      }: {
        onlySSL = true;
        useACMEHost = edgeCert;
        listen = [
          {
            addr = "127.0.0.1";
            port = localTlsPort;
            ssl = true;
            proxyProtocol = true;
          }
        ];
        inherit locations;
        extraConfig =
          ''
            set_real_ip_from 127.0.0.1;
            real_ip_header proxy_protocol;
          ''
          + extraConfig;
      };
    in {
      options.cosmos.services.netbird = {
        localVhosts = mkOption {
          type = attrsOf (submodule {
            options.upstream = mkOption {
              type = str;
              example = "http://100.68.151.172:3031";
              description = "Mesh address to forward to; a literal, since den cannot read another host's config.";
            };
          });
          default = {};
          description = ''
            Domains this host's nginx serves instead of netbird-proxy, for names
            the proxy rejects (the apex is not a label beneath baseDomain).
            They bypass CrowdSec and the identity gate: public content only.
          '';
        };

        # Not through netbird-proxy: management exits without OIDC discovery, and the proxy needs management.
        oidc.idp = {
          domain = mkOption {
            type = nullOr str;
            default = null;
            example = "auth.lvdar.nl";
            description = "OIDC provider domain served from this host's nginx.";
          };
          upstream = mkOption {
            type = nullOr str;
            default = null;
            example = "https://100.68.151.172:8443";
            description = ''
              The IdP peer's mesh address. An address, not a name: nginx resolves
              a literal proxy_pass host at startup, before NetBird's resolver is up.
            '';
          };
        };

        passthrough = mkOption {
          type = attrsOf str;
          default = {};
          description = "Hostname → address and port its TLS connections go to, unopened and with PROXY protocol. Apps add entries on the `tls-passthrough` quirk.";
        };

        services = mkOption {
          type = attrsOf service;
          default = {};
          description = ''
            Reverse-proxy services, the only internet-reachable surface. Apps
            publish entries on the `netbird-service` quirk from their own aspect.
          '';
        };

        dnsPeers = mkOption {
          type = listOf str;
          default = [];
          example = ["endeavour" "gaia"];
          description = ''
            Peers whose unbound answers the mesh domain for every peer, in order
            of preference. Each must answer on the mesh (cosmos.services.unbound.mesh).
          '';
        };

        mesh = {
          groups = mkOption {
            type = attrsOf (listOf str);
            default = {};
            description = "Peer groups (named nix-<name>) the reconciler keeps to exactly these peer names.";
          };

          policies = mkOption {
            type = attrsOf policy;
            default = {};
            description = ''
              Access policies (named nix-<name>), the whole of mesh access: once
              any exist, NetBird's built-in All -> All policy is disabled.
            '';
          };

          fleet = mkOption {
            type = listOf str;
            default = [];
            description = "Peers that reach each other freely. Empty leaves mesh policy to NetBird's All -> All.";
          };

          resolvers = mkOption {
            type = listOf str;
            default = [];
            description = "Peers every peer may reach on udp/tcp 53; without it non-fleet peers resolve no mesh names.";
          };

          operators = mkOption {
            type = listOf str;
            default = [];
            description = "Non-fleet peers that reach every fleet host on any port; the fleet cannot reach them.";
          };

          operatorCallbacks = mkOption {
            type = attrsOf (grant "Fleet peers that may open connections to the operators.");
            default = {};
            description = "Exceptions letting fleet peers reach every operator on one protocol and port range.";
          };

          guests = mkOption {
            type = attrsOf (grant "Fleet peers the guests may open connections to.");
            default = {};
            description = ''
              Peers whose setup key auto-assigns `nix-guest-<name>`: they reach
              `peers` on one port range and nothing else. Setup-key peers skip
              peer approval, so the key's limits are the admission control.
            '';
          };
        };
      };

      config = {
        assertions = let
          known = lib.attrNames mesh.groups ++ setupKeyGroups ++ ["All"];
          # A passed-through name served elsewhere would be decrypted here, or publish a mesh-only one.
          claimed = map (s: s.domain) (lib.attrValues cfg.services) ++ lib.attrNames (lib.attrByPath ["cosmos" "services" "unbound" "localRecords"] {} config);
          twice = lib.intersectLists (lib.attrNames cfg.passthrough) claimed;
        in
          [
            {
              assertion = twice == [];
              message = "cosmos.services.netbird.passthrough: ${lib.concatStringsSep ", " twice} is also a netbird service or a mesh DNS record.";
            }
          ]
          ++ lib.mapAttrsToList (name: p: {
            assertion = lib.all (g: lib.elem g known) (p.sources ++ p.destinations);
            message = "cosmos.services.netbird.mesh.policies.${name} names a group that is not in mesh.groups.";
          })
          mesh.policies;

        cosmos.services.netbird.services = lib.mkMerge netbird-service;
        cosmos.services.netbird.passthrough = lib.mkMerge tls-passthrough;
        cosmos.services.netbird.mesh = lib.mkMerge [
          {guests = lib.mkMerge netbird-mesh-guest;}

          (lib.mkIf (mesh.fleet != []) {
            groups = {
              inherit (mesh) fleet resolvers;
            };
            policies = {
              fleet = {
                description = "The fleet's own machines, freely";
                sources = ["fleet"];
                destinations = ["fleet"];
                bidirectional = true;
              };
              dns-udp = {
                description = "Every peer may resolve names";
                sources = ["All"];
                destinations = ["resolvers"];
                protocol = "udp";
                ports = {
                  start = 53;
                  end = 53;
                };
              };
              dns-tcp = {
                description = "Every peer may resolve names, over tcp too";
                sources = ["All"];
                destinations = ["resolvers"];
                protocol = "tcp";
                ports = {
                  start = 53;
                  end = 53;
                };
              };
            };
          })

          (lib.mkIf (mesh.fleet != [] && mesh.operators != []) {
            groups =
              {inherit (mesh) operators;}
              // lib.mapAttrs' (n: c: lib.nameValuePair "callback-${n}" c.peers) mesh.operatorCallbacks;
            policies =
              {
                operators = {
                  description = "Operator devices into the fleet, not back";
                  sources = ["operators"];
                  destinations = ["fleet"];
                };
              }
              // lib.mapAttrs' (n: c:
                lib.nameValuePair "callback-${n}" {
                  description = "Fleet peers back to operator devices, ${c.protocol} ${toString c.ports.start}-${toString c.ports.end}";
                  sources = ["callback-${n}"];
                  destinations = ["operators"];
                  inherit (c) protocol ports;
                })
              mesh.operatorCallbacks;
          })

          (lib.mkIf (mesh.fleet != []) {
            groups = lib.mapAttrs' (n: g: lib.nameValuePair "guest-${n}-targets" g.peers) mesh.guests;
            policies =
              lib.mapAttrs' (n: g:
                lib.nameValuePair "guest-${n}" {
                  description = "Setup-key guests to ${ref "guest-${n}-targets"}, ${g.protocol} ${toString g.ports.start}-${toString g.ports.end}";
                  sources = ["guest-${n}"];
                  destinations = ["guest-${n}-targets"];
                  inherit (g) protocol ports;
                })
              mesh.guests;
          })
        ];

        sops.secrets = {
          # coturn's preStart reads this as the service user; root-only gives EACCES.
          "netbird/coturn-password" = {
            owner = "turnserver";
            generate = {
              rule = "base64";
              length = 32;
            };
          };
          "netbird/turn-secret".generate = {
            rule = "base64";
            length = 32;
          };
          "netbird/datastore-encryption-key".generate = {
            rule = "base64";
            length = 32;
          };
          "netbird/proxy-token" = {};
          "netbird/api-token" = {};
        };

        cosmos.system.impermanence.persist.directories =
          [
            {
              directory = "/var/lib/netbird-mgmt";
              user = "root";
              group = "root";
              mode = "0750";
            }
            {
              directory = "/var/lib/netbird-proxy";
              user = "root";
              group = "root";
              mode = "0750";
            }
          ]
          # The OIDC bootstrap cache must survive the root wipe.
          ++ lib.optional (cfg.oidc.idp.domain != null) {
            directory = "/var/cache/nginx";
            user = "nginx";
            group = "nginx";
            mode = "0700";
          };

        # Management exits if OIDC discovery fails; unlimited restarts keep it out of
        # the rate limiter, so activation does not fail and deploy-rs not roll back.
        systemd.services.netbird-management.unitConfig.StartLimitIntervalSec = 0;
        systemd.services.netbird-proxy.unitConfig.StartLimitIntervalSec = 0;

        services.netbird.server = {
          enable = true;
          enableNginx = true;
          inherit (cfg) domain;

          coturn = {
            enable = true;
            passwordFile = config.sops.secrets."netbird/coturn-password".path;
          };

          management = {
            inherit (cfg) dnsDomain;
            oidcConfigEndpoint = "${oidcAuthority}/.well-known/openid-configuration";
            singleAccountModeDomain = cfg.dnsDomain;

            settings = {
              DataStoreEncryptionKey._secret =
                config.sops.secrets."netbird/datastore-encryption-key".path;

              # Module default is a placeholder that warns; this flake aborts on warn.
              TURNConfig.Secret._secret =
                config.sops.secrets."netbird/turn-secret".path;

              # The SNI splitter and the proxy both speak PROXY protocol: only loopback is trustworthy.
              ReverseProxy = {
                TrustedHTTPProxies = ["127.0.0.1/32"];
                TrustedHTTPProxiesCount = 1;
              };

              # Endpoints unset on purpose: filled from the discovery document.
              PKCEAuthorizationFlow.ProviderConfig = {
                Audience = oidcClientId;
                ClientID = oidcClientId;

                # Loopback only (the CLI flow): a port-less dashboard URL here hijacks the CLI's code.
                # Keep in sync with the localhost entries in oauth2.netbird.originUrl above.
                RedirectURLs = [
                  "http://localhost:53000"
                  "http://localhost:54000"
                ];
              };

              # Only defaulted alongside the embedded IdP; empty, every API call is rejected.
              HttpConfig = {
                AuthAudience = oidcClientId;
                AuthClientID = oidcClientId;
                AuthUserIDClaim = "sub";
                # Unset, the IdP rejects bearer-auth logins (no redirect_uri).
                AuthCallbackURL = "https://${cfg.domain}/api/reverse-proxy/callback";
              };
            };
          };

          dashboard.settings = {
            AUTH_AUTHORITY = oidcAuthority;
            AUTH_CLIENT_ID = oidcClientId;
            AUTH_AUDIENCE = oidcClientId;

            # kanidm strips fragments (kanidm#3217), so `/#callback` never matches; these must not be
            # dashboard pages. Keep in sync with oauth2.netbird.originUrl above.
            AUTH_REDIRECT_URI = "/callback";
            AUTH_SILENT_REDIRECT_URI = "/silent-callback";
          };
        };

        security.acme.certs.${edgeCert} = {
          domain = lib.head edgeDomains;
          extraDomainNames = lib.tail edgeDomains;
        };

        # Loopback-only; the SNI splitter owns the public socket.
        services.nginx.virtualHosts =
          {
            # Last resort for a Host this listener does not serve; edgeCert
            # keeps browsers from coalescing other domains onto it.
            "_" =
              edgeVhost {}
              // {
                default = true;
                extraConfig = "return 421;";
              };

            # Callback paths are not exported; serve the 404 page (same OidcProvider layout) as a 200.
            ${cfg.domain} = edgeVhost {
              locations = lib.genAttrs ["= /callback" "= /silent-callback"] (_: {
                extraConfig = "try_files /404.html =404;";
              });
            };
          }
          # proxy_ssl_verify off: the peer's cert cannot match the mesh address; the hop is inside WireGuard.
          // lib.optionalAttrs (cfg.oidc.idp.domain != null) {
            ${cfg.oidc.idp.domain} = edgeVhost {
              locations = {
                "/".proxyPass = cfg.oidc.idp.upstream;
                # Management needs this document over the mesh it brings up; serve it stale from cache.
                # See docs/src/restore.md#the-cold-start-deadlock.
                "= ${oidcPath}" = {
                  proxyPass = "${cfg.oidc.idp.upstream}${oidcPath}";
                  extraConfig = ''
                    proxy_ssl_verify off;
                    proxy_cache oidc_bootstrap;
                    # kanidm sends no-store, which nginx honours by caching nothing. Ignoring it is safe only
                    # here: the discovery document is public metadata with no session or token material.
                    proxy_ignore_headers Cache-Control Expires Set-Cookie;
                    proxy_cache_valid 200 10m;
                    proxy_cache_use_stale error timeout
                      http_500 http_502 http_503 http_504;
                    proxy_cache_background_update on;
                    proxy_cache_lock on;
                    # Bounded so a dead peer fails over to the cache quickly
                    # instead of sitting in management's startup timeout.
                    proxy_connect_timeout 3s;
                    proxy_read_timeout 5s;
                  '';
                };
              };
              extraConfig = ''
                proxy_ssl_verify off;
              '';
            };
          }
          # Plain HTTP inside WireGuard.
          // lib.mapAttrs (_: vhost:
            edgeVhost {
              locations."/" = {
                proxyPass = vhost.upstream;
                proxyWebsockets = true;
              };
            })
          cfg.localVhosts;

        # inactive=365d so the entry survives an IdP outage of any length.
        services.nginx.appendHttpConfig = lib.mkIf (cfg.oidc.idp.domain != null) ''
          proxy_cache_path /var/cache/nginx/oidc-bootstrap
            levels=1:2 keys_zone=oidc_bootstrap:1m max_size=1m
            inactive=365d use_temp_path=off;
        '';

        # Must not terminate: netbird-proxy answers ACME tls-alpn-01 on this socket.
        services.nginx.streamConfig = ''
          map $ssl_preread_server_name $netbird_upstream {
          ${lib.concatMapStrings (d: "  ${d}  127.0.0.1:${toString localTlsPort};\n") edgeDomains}${lib.concatStrings (lib.mapAttrsToList (d: upstream: "  ${d}  ${upstream};\n") cfg.passthrough)}  default  127.0.0.1:${toString proxyPort};
          }

          server {
            listen 443;
            listen [::]:443;
            ssl_preread on;
            proxy_protocol on;
            proxy_pass $netbird_upstream;
          }
        '';

        # L4 services bypass the SNI split and hit netbird-proxy directly.
        networking.firewall = let
          l4 = lib.filterAttrs (_: s: s.listenPort != null) cfg.services;
        in {
          allowedTCPPorts = [443] ++ lib.mapAttrsToList (_: s: s.listenPort) l4;
          allowedUDPPorts = lib.mapAttrsToList (_: s: s.listenPort) (lib.filterAttrs (_: s: s.mode == "udp") l4);
        };

        # Idempotent, so a wiped crowdsec database is re-populated without invalidating the key.
        systemd.services.netbird-proxy-crowdsec = lib.mkIf config.services.crowdsec.enable {
          description = "Register netbird-proxy as a CrowdSec bouncer";
          after = ["crowdsec.service"];
          requires = ["crowdsec.service"];
          before = ["netbird-proxy.service"];
          wantedBy = ["netbird-proxy.service"];

          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            StateDirectory = "netbird-proxy";
            StateDirectoryMode = "0750";
          };

          path = [config.services.crowdsec.package pkgs.openssl];

          script = ''
            key_file=${lib.escapeShellArg crowdsecKeyFile}

            if [ ! -s "$key_file" ]; then
              umask 077
              openssl rand -base64 32 | tr -d '\n' > "$key_file"
            fi

            cscli bouncers add netbird-proxy --key "$(cat "$key_file")" 2>/dev/null \
              || echo "netbird-proxy: bouncer already registered"
          '';
        };

        # nixpkgs ships no module for netbird-proxy.
        systemd.services.netbird-proxy = {
          description = "NetBird reverse proxy";
          documentation = ["https://docs.netbird.io/manage/reverse-proxy"];

          after = ["network.target" "netbird-management.service"];
          wants = ["netbird-management.service"];
          wantedBy = ["multi-user.target"];

          environment =
            {
              NB_PROXY_DOMAIN = baseDomain;
              NB_PROXY_ADDRESS = ":${toString proxyPort}";
              NB_PROXY_MANAGEMENT_ADDRESS = "http://127.0.0.1:${toString mgmtPort}";
              NB_PROXY_ALLOW_INSECURE = "true";
              NB_PROXY_ACME_CERTIFICATES = "true";
              NB_PROXY_ACME_CHALLENGE_TYPE = "tls-alpn-01";
              NB_PROXY_CERTIFICATE_DIRECTORY = "/var/lib/netbird-proxy/certs";
              NB_PROXY_GEO_DATA_DIR = "/var/lib/netbird-proxy/geolocation";
              # Default /var/lib/netbird is unwritable under ProtectSystem=strict
              # and belongs to the agent; two daemons must not share state.json.
              NB_STATE_DIR = "/var/lib/netbird-proxy";
              # Otherwise every client IP reads as 127.0.0.1.
              NB_PROXY_PROXY_PROTOCOL = "true";
              NB_PROXY_TRUSTED_PROXIES = "127.0.0.1/32,::1/128";
              NB_PROXY_REQUIRE_SUBDOMAIN = "true";
            }
            // lib.optionalAttrs config.services.crowdsec.enable {
              NB_PROXY_CROWDSEC_API_URL = "http://127.0.0.1:${toString config.cosmos.services.crowdsec.lapiPort}";
            };

          serviceConfig = {
            LoadCredential =
              ["token:${config.sops.secrets."netbird/proxy-token".path}"]
              ++ lib.optional config.services.crowdsec.enable "crowdsec-key:${crowdsecKeyFile}";
            Restart = "always";
            RestartSec = "5s";
            StateDirectory = "netbird-proxy";
            StateDirectoryMode = "0750";
            WorkingDirectory = "/var/lib/netbird-proxy";
            # NET_BIND_SERVICE for L4 services below 1024; without it the proxy silently never binds.
            AmbientCapabilities = ["CAP_NET_ADMIN" "CAP_NET_BIND_SERVICE"];
            CapabilityBoundingSet = ["CAP_NET_ADMIN" "CAP_NET_BIND_SERVICE"];

            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectHome = true;
            ProtectSystem = "strict";
            RestrictSUIDSGID = true;
          };

          script = ''
            export NB_PROXY_TOKEN="$(cat "$CREDENTIALS_DIRECTORY/token")"
            ${lib.optionalString config.services.crowdsec.enable ''
              export NB_PROXY_CROWDSEC_API_KEY="$(cat "$CREDENTIALS_DIRECTORY/crowdsec-key")"
            ''}
            exec ${lib.getExe pkgs.netbird-proxy}
          '';
        };

        # NoNewPrivileges unit: no exec transitions out of this profile.
        security.apparmor.policies.netbird-proxy = {
          inherit (config.cosmos.security.apparmor) state;
          profile = ''
            abi <abi/5.0>,
            include <tunables/global>

            profile netbird-proxy ${lib.getExe pkgs.netbird-proxy} flags=(attach_disconnected,mediate_deleted) {
              include <abstractions/base-strict>
              include <abstractions/nameservice>
              include <abstractions/ssl_certs>

              capability net_admin,
              capability net_bind_service,

              network inet stream,
              network inet6 stream,
              network inet dgram,
              network inet6 dgram,
              network netlink raw,
              network netlink dgram,

              ${lib.getExe pkgs.netbird-proxy} mr,

              /var/lib/netbird-proxy/ rw,
              /var/lib/netbird-proxy/** rwkl,
              /tmp/ r,
              owner /tmp/** rwk,

              @{PROC}/sys/net/core/somaxconn r,
              owner @{PROC}/@{pid}/{stat,status,limits,cgroup,mountinfo} r,
              owner @{PROC}/@{pid}/net/** r,
              @{sys}/class/net/ r,
              @{sys}/devices/**/net/** r,
              @{sys}/fs/cgroup/** r,
              /dev/net/tun rw,

              # The system-info report sent to management: kernel, machine id, disks, DMI.
              /etc/machine-id r,
              @{PROC}/sys/kernel/{hostname,osrelease} r,
              @{run}/udev/data/b@{int}:@{int} r,
              @{sys}/block/ r,
              @{sys}/devices/**/block/*/{dev,size} r,
              @{sys}/devices/**/{model,type,vendor} r,
              @{sys}/devices/virtual/dmi/id/* r,
              @{sys}/firmware/dmi/tables/DMI r,

              deny capability dac_override,
              deny capability dac_read_search,
              deny capability sys_admin,
              deny capability sys_ptrace,
              deny /run/credentials/** rwlkmx,
              deny /run/secrets{,.d}/** rwlkmx,
              deny /run/secrets-for-users{,.d}/** rwlkmx,
              deny /persist/** rwlkmx,
              deny /var/lib/{netbird,netbird-mgmt,acme,stalwart,crowdsec,bulwark,gatus,private}/** rwlkmx,
              deny /etc/ssh/ssh_host_* rwlkmx,

              include if exists <local/netbird-proxy>
            }
          '';
        };

        # Timer-driven, NOT multi-user.target: it cannot succeed before peers enrol and a real
        # token exists, and an activation failure makes deploy-rs roll back.
        systemd.services.netbird-services =
          apiUnit "Reconcile declared NetBird groups, policies, DNS and reverse-proxy services"
          (apiScript "netbird-reconcile" ./_reconcile.sh {DESIRED = "${desired}";});

        systemd.timers.netbird-services = {
          description = "Periodically reconcile NetBird with its declared state";
          wantedBy = ["timers.target"];
          timerConfig = {
            OnBootSec = "2min";
            OnUnitActiveSec = "5min";
            Unit = "netbird-services.service";
          };
        };

        systemd.services.netbird-token-expiry =
          apiUnit "Warn before the NetBird API token expires"
          (apiScript "netbird-token-expiry" ./_token-expiry.sh {WARN_DAYS = toString tokenExpiryWarnDays;});

        systemd.timers.netbird-token-expiry = {
          description = "Periodically check the NetBird API token's expiry";
          wantedBy = ["timers.target"];
          timerConfig = {
            OnCalendar = "daily";
            RandomizedDelaySec = "1h";
            Persistent = true;
            Unit = "netbird-token-expiry.service";
          };
        };

        services.prometheus.exporters.node.extraFlags = ["--collector.textfile.directory=${proxyAddressDir}"];

        systemd.services.netbird-proxy-address = {
          description = "Export netbird-proxy's mesh address for the hosts it targets";
          after = ["netbird-management.service"];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe reportProxyAddress;
            StateDirectory = "netbird-proxy-address";
            StateDirectoryMode = "0755";

            CapabilityBoundingSet = [""];
            NoNewPrivileges = true;
            PrivateNetwork = true;
            PrivateTmp = true;
            ProtectHome = true;
            ProtectSystem = "strict";
          };
        };

        # Timer-driven: the proxy peer appears only once management is up and the proxy has enrolled.
        systemd.timers.netbird-proxy-address = {
          description = "Periodic netbird-proxy address export";
          wantedBy = ["timers.target"];
          timerConfig = {
            OnBootSec = "1min";
            OnUnitActiveSec = "1min";
            Unit = "netbird-proxy-address.service";
          };
        };
      };
    };
  };
}
