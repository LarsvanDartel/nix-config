# services.app-ingress — an IPv6 address per name: nginx on endeavour hands each to its app, .edge holds gaia's own names, app-dns publishes the public ones.
{
  den,
  inputs,
  lib,
  ...
}: let
  inherit (lib) mkOption;
  inherit (lib.types) attrsOf bool enum nullOr str submodule;
  inherit (import ../core/_networks.nix {inherit inputs;}) appAddress clusterDns4 edgeNameAddress edgePrefix gaiaAddress4 meshAppAddress meshAppPrefix;

  # Served by gaia itself. Not netbird and mail: STUN, SMTP and reverse DNS need gaia's main address.
  gaiaNames = ["ntfy.lvdar.nl" "status.lvdar.nl" "webmail.lvdar.nl"];
in {
  # See docs/src/networking.md#an-address-per-app.
  den.aspects.services.app-ingress = {
    includes = [den.aspects.services.nginx den.aspects.services.edge-tunnel.client den.policies.tls-passthrough];

    nixos = {
      config,
      pkgs,
      tls-passthrough,
      ...
    }: let
      cfg = config.cosmos.services.app-ingress;

      # The source address for local backends, so that they trust its PROXY header and no other local client's.
      localSource = "127.0.0.2";

      listeners =
        lib.mapAttrsToList (name: entry:
          entry
          // {
            public = entry.exposure == "public";
            address =
              (
                if entry.exposure == "public"
                then appAddress
                else meshAppAddress
              )
              name;
          })
        cfg.names;
      public = lib.filter (e: e.public) listeners;
      meshInterface = config.services.netbird.clients.default.interface;
      withHttps = lib.filter (e: e.https != null) listeners;

      # The cluster's DNS is asked at run time: nginx starts without k3s and follows a recreated Service.
      server = {
        listen,
        backend,
        proxyProtocol ? false,
      }: ''
        server {
          listen ${listen};
          ${
          if lib.hasInfix ".svc.cluster.local:" backend
          then ''
            resolver ${clusterDns4} valid=30s ipv6=off;
            set $app_backend ${backend};
            proxy_pass $app_backend;''
          else "proxy_pass ${backend};"
        }
          ${lib.optionalString proxyProtocol "proxy_protocol on;"}
          ${lib.optionalString (proxyProtocol && lib.hasPrefix "127." backend) "proxy_bind ${localSource};"}
          proxy_connect_timeout 5s;
          proxy_timeout 1d;
        }
      '';
      extra = protocol: suffix:
        lib.concatMap (e:
          lib.mapAttrsToList (port: backend:
            server {
              listen = "[${e.address}]:${port}${suffix}";
              inherit backend;
            })
          e.${protocol})
        listeners;
      ports = protocol: lib.unique (lib.concatMap (e: map lib.toInt (lib.attrNames e.${protocol})) public);

      desired = pkgs.writeText "app-dns.json" (builtins.toJSON (
        map (e: {
          inherit (e) name address;
          https = e.https != null;
        })
        public
        ++ map (name: {
          inherit name;
          address = edgeNameAddress name;
          https = true;
        })
        gaiaNames
      ));

      publish = pkgs.writeShellApplication {
        name = "app-dns";
        runtimeInputs = [pkgs.curl pkgs.jq];
        text = builtins.readFile ./_app-dns.sh;
      };
    in {
      options.cosmos.services.app-ingress = {
        names = mkOption {
          default = {};
          description = "Hostname → what its own address serves. Apps with a cosmos.k8s.tls or tls-front entry are in it already.";
          type = attrsOf (submodule ({name, ...}: {
            options = {
              name = mkOption {
                type = str;
                default = name;
                readOnly = true;
                internal = true;
              };
              exposure = mkOption {
                type = enum ["public" "mesh"];
                default = "public";
                description = "public: reached through gaia and published in DNS. mesh: only over NetBird, without a PROXY header.";
              };
              https = mkOption {
                type = nullOr str;
                default = null;
                description = "Backend of port 443, which ends TLS itself and, for a public name, gets a PROXY header. Port 80 redirects to it.";
              };
              tcp = mkOption {
                type = attrsOf str;
                default = {};
                description = "More TCP ports → backend, without a PROXY header.";
              };
              udp = mkOption {
                type = attrsOf str;
                default = {};
                description = "UDP ports → backend.";
              };
            };
          }));
        };

        localSource = mkOption {
          type = str;
          default = localSource;
          readOnly = true;
          description = "Where local backends see these connections come from; they trust its PROXY header.";
        };

        publish = mkOption {
          type = bool;
          default = false;
          description = "Whether app-dns keeps the names' DNS records.";
        };
      };

      config = {
        assertions = let
          missing = lib.subtractLists (lib.attrNames cfg.names) (lib.concatMap lib.attrNames tls-passthrough);
          addresses = map (e: e.address) listeners;
          # Names the fleet's DNS sends to a mesh address that nothing here serves.
          unserved = lib.subtractLists (map (e: e.name) (lib.filter (e: !e.public) listeners)) (lib.attrNames (
            lib.filterAttrs (name: lib.elem (meshAppAddress name)) config.cosmos.services.unbound.localRecords
          ));
        in [
          {
            assertion = missing == [];
            message = "cosmos.services.app-ingress: ${lib.concatStringsSep ", " missing} passes through gaia but has no address of its own.";
          }
          {
            assertion = unserved == [];
            message = "cosmos.services.app-ingress: ${lib.concatStringsSep ", " unserved} has a mesh DNS record but no address of its own.";
          }
          {
            assertion = lib.allUnique addresses;
            message = "cosmos.services.app-ingress: two names hash to one address.";
          }
        ];

        cosmos.services.app-ingress.names = lib.mkMerge (lib.concatLists (lib.mapAttrsToList (namespace:
            lib.mapAttrsToList (deployment: tls:
              lib.mapAttrs (_: _: {
                inherit (tls) exposure;
                https = lib.mkDefault "${deployment}-tls.${namespace}.svc.cluster.local:8443";
              })
              tls.upstreams))
          config.cosmos.k8s.tls));

        services.nginx = {
          streamConfig = lib.concatStrings (
            map (e:
              server {
                listen = "[${e.address}]:443";
                backend = e.https;
                proxyProtocol = e.public;
              })
            withHttps
            ++ extra "tcp" ""
            ++ extra "udp" " udp"
          );
          virtualHosts.app-ingress = {
            serverName = "_";
            listen =
              map (e: {
                addr = "[${e.address}]";
                port = 80;
              })
              withHttps;
            locations."/".return = "308 https://$host$request_uri";
          };
        };

        cosmos.networking.edgePorts = lib.genAttrs ["tcp" "udp"] ports;
        networking.localCommands = ''
          ${pkgs.iproute2}/bin/ip -6 route replace local ${meshAppPrefix} dev lo
        '';
        # First the same ports for devices at home, which come in over the LAN. Then the mesh-only
        # addresses: a LAN device may route them here by hand, so only the mesh gets through.
        networking.firewall.extraCommands =
          lib.concatMapStrings (e:
            lib.concatMapStrings (protocol:
              lib.concatMapStrings (port: ''
                ip6tables -A nixos-fw -d ${e.address} -p ${protocol} --dport ${port} -j nixos-fw-accept
              '') (lib.attrNames e.${protocol})) ["tcp" "udp"])
          public
          + ''
            ip6tables -A nixos-fw -i ${meshInterface} -d ${meshAppPrefix} -p tcp -m multiport --dports 80,443 -j nixos-fw-accept
            ip6tables -w -N mesh-apps 2>/dev/null || true
            ip6tables -w -F mesh-apps
            ip6tables -w -D INPUT -d ${meshAppPrefix} -j mesh-apps 2>/dev/null || true
            ip6tables -w -I INPUT 1 -d ${meshAppPrefix} -j mesh-apps
            ip6tables -w -A mesh-apps -i ${meshInterface} -j RETURN
            ip6tables -w -A mesh-apps -i lo -j RETURN
            ip6tables -w -A mesh-apps -j DROP
          '';
        networking.firewall.extraStopCommands = ''
          ip6tables -w -D INPUT -d ${meshAppPrefix} -j mesh-apps 2>/dev/null || true
          ip6tables -w -F mesh-apps 2>/dev/null || true
          ip6tables -w -X mesh-apps 2>/dev/null || true
        '';

        # Timer only: a Cloudflare error must not fail a deploy.
        systemd = lib.mkIf cfg.publish {
          services.app-dns = {
            description = "Keep the DNS records of names with their own address";
            wants = ["network-online.target"];
            after = ["network-online.target" "nss-lookup.target"];
            environment = {
              DESIRED = desired;
              IPV4 = gaiaAddress4;
            };
            serviceConfig = {
              Type = "oneshot";
              DynamicUser = true;
              LoadCredential = ["token:${config.sops.secrets."cloudflare/dns".path}"];
              ExecStart = lib.getExe publish;
            };
          };
          timers.app-dns = {
            description = "Periodically keep the DNS records of names with their own address";
            wantedBy = ["timers.target"];
            timerConfig = {
              OnBootSec = "3min";
              OnUnitActiveSec = "15min";
            };
          };
        };
        sops.secrets."cloudflare/dns" = {};
      };
    };
  };

  den.aspects.services.app-ingress.edge.nixos = {pkgs, ...}: {
    # nginx listens on every address; Hetzner routes the whole /64 here.
    networking.localCommands = ''
      ${pkgs.iproute2}/bin/ip -6 route replace local ${edgePrefix} dev lo
    '';
  };
}
