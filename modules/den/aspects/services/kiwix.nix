# services.kiwix — offline references behind kanidm: the judge languages' DevDocs at devdocs.lvdar.nl, Wikipedia at wiki.lvdar.nl.
{
  den,
  inputs,
  ...
}: let
  defaultDocsPort = 8100;
  defaultWikiPort = 8101;
  oauthPort = 4183;
  docsBackendPort = 8102;
  wikiBackendPort = 8103;

  # docsDomain is hand-synced with services/_genix.nix, which names it in genix's /etc/hosts.
  docsDomain = "devdocs.lvdar.nl";
  wikiDomain = "wiki.lvdar.nl";
in {
  den.aspects.services.kiwix = {
    includes = with den.aspects.services; [nginx netbird.client];

    # Ungated: kanidm SSO in front of both vhosts is a full login.
    netbird-service = {host, ...}: {
      devdocs = {
        bearerAuth.enable = false;
        targets = [
          {
            peer = host.name;
            port = defaultDocsPort;
          }
        ];
      };
      wiki = {
        bearerAuth.enable = false;
        targets = [
          {
            peer = host.name;
            port = defaultWikiPort;
          }
        ];
      };
    };

    kanidm-provision = {
      groups.kiwix-users = {
        overwriteMembers = false;
        members = ["lvdar"];
      };
      # Wikipedia only; contest-users reach devdocs through kiwix-users but not this.
      groups.kiwix-wiki-users = {
        overwriteMembers = false;
        members = ["lvdar"];
      };

      oauth2.kiwix = {
        displayName = "Kiwix";
        basicSecret = "keys/kiwix/oauth-client-secret";
        originUrl = map (d: "https://${d}/oauth2/callback") [docsDomain wikiDomain];
        originLanding = "https://${docsDomain}";
        scopeMaps.kiwix-users = ["openid" "profile" "email"];
        # Not groups_name: the full group list pushes the session cookie past 4 kB and nginx 502s the callback.
        claimMaps.kiwix_groups = {
          joinType = "array";
          valuesByGroup.kiwix-wiki-users = ["kiwix-wiki-users"];
        };
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      utils,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.types) listOf port str;

      cfg = config.cosmos.services.kiwix;
      kiwix = pkgs.kiwix-tools;

      # The judge languages (services/domjudge/languages.nix). Kiwix keeps only the last two releases
      # of each, so a cold build 404s once one here rotates out; bump with the .zim.sha256 next to it.
      devdocs = lib.mapAttrsToList (name: {
        release,
        hash,
      }:
        pkgs.fetchurl {
          url = "https://download.kiwix.org/zim/devdocs/devdocs_en_${name}_${release}.zim";
          inherit hash;
        }) {
        c = {
          release = "2026-10";
          hash = "sha256-W1wAzYPAy/x+iSIHIa+7wVzoIhDWIimsNjmhaaM1JDE=";
        };
        cpp = {
          release = "2026-10";
          hash = "sha256-7kheNVGzuPzXaQEm3f2NlqY7jIW3vYHGyzSomhoKAXk=";
        };
        openjdk = {
          release = "2026-08";
          hash = "sha256-SLBZEx/p+KqI3GZDksXMasWEQmLRQHsMMzkaKFycv48=";
        };
        kotlin = {
          release = "2026-10";
          hash = "sha256-QXEl9NcbnSX7fGFgA6Ez7D/vtJqX7fiaCjAox2/0c+U=";
        };
        python = {
          release = "2026-10";
          hash = "sha256-+axyu5nAsp9X3f8caG6Dtjs1Vo013Fi2O91+9VSoMAk=";
        };
        rust = {
          release = "2026-10";
          hash = "sha256-kDUPDPVbJhkLf9w7UvBvsmPYNdRFj3yHC+FaCmqFYCM=";
        };
        go = {
          release = "2026-10";
          hash = "sha256-zprD+htIDkcH5T7Ku4semHZL2AbK+41WK8Ff4OBazPg=";
        };
        javascript = {
          release = "2026-10";
          hash = "sha256-pKcM/9xo0scNQP9r1Vv0LHDS4YwkReW0gbIta5SV80Q=";
        };
        node = {
          release = "2026-08";
          hash = "sha256-MGC9A+5DaSCwO1TekI3jaKWONNnpZTTr2FvacSBoaSE=";
        };
      };

      serve = description: backendPort: args: {
        inherit description;
        after = ["network.target"];
        wantedBy = ["multi-user.target"];
        serviceConfig = {
          ExecStart = utils.escapeSystemdExecArgs ([(lib.getExe' kiwix "kiwix-serve") "--address" "127.0.0.1" "--port" backendPort] ++ args);
          User = "kiwix";
          Group = "kiwix";
          Restart = "on-failure";
          CapabilityBoundingSet = [""];
          LockPersonality = true;
          MemoryDenyWriteExecute = true;
          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          PrivateUsers = true;
          ProtectClock = true;
          ProtectControlGroups = true;
          ProtectHome = true;
          ProtectHostname = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectProc = "invisible";
          ProtectSystem = "strict";
          RestrictAddressFamilies = ["AF_INET" "AF_INET6" "AF_NETLINK" "AF_UNIX"];
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          SystemCallArchitectures = "native";
          SystemCallFilter = ["@system-service" "~@privileged" "~@resources"];
        };
      };

      library = "${cfg.dataDir}/library.xml";

      # Kiwix redirects <book>.zim to the newest release and publishes a metalink next to each one,
      # which aria2c downloads from several mirrors and checks.
      update = pkgs.writeShellApplication {
        name = "kiwix-wiki-update";
        runtimeInputs = [pkgs.aria2 pkgs.coreutils pkgs.curl kiwix];
        text = ''
          keep=()
          for book in "$@"; do
            url=$(curl -fsSIL -o /dev/null -w '%{url_effective}' "https://download.kiwix.org/zim/$book.zim")
            rel=''${url##*/zim/}
            if ! [[ $rel =~ ^[a-z_]+/''${book}_[0-9]{4}-[0-9]{2}\.zim$ ]]; then
              echo "$book: unexpected release path $url" >&2
              exit 1
            fi
            name=''${rel#*/}
            if [ ! -e "$name" ] || [ -e "$name.aria2" ]; then
              aria2c --follow-metalink=mem --continue=true --check-integrity=true --file-allocation=none \
                --auto-file-renaming=false --summary-interval=0 --console-log-level=warn \
                "https://download.kiwix.org/zim/$rel.meta4"
            fi
            keep+=("$name")
          done

          rm -f library.xml.new
          for name in "''${keep[@]}"; do
            kiwix-manage library.xml.new add "$PWD/$name"
          done
          mv library.xml.new library.xml

          for f in *.zim *.zim.aria2; do
            [ -e "$f" ] || continue
            for name in "''${keep[@]}"; do
              [ "$f" = "$name" ] && continue 2
            done
            rm -f "$f"
          done
        '';
      };
    in {
      options.cosmos.services.kiwix = {
        docs.port = mkOption {
          type = port;
          default = defaultDocsPort;
        };
        wiki = {
          port = mkOption {
            type = port;
            default = defaultWikiPort;
          };
          books = mkOption {
            type = listOf str;
            default = ["wikipedia_en_all_maxi"];
            description = "Kiwix book names (download.kiwix.org/zim/<name>.zim) served at ${wikiDomain}, kept at their newest release.";
          };
        };
        dataDir = mkOption {
          type = str;
          default = "/tank/kiwix";
          description = "Where the wiki books are downloaded; not snapshotted or backed up, since Kiwix is the source.";
        };
      };

      config = {
        cosmos.services.netbird.client.exposedPorts = [cfg.docs.port cfg.wiki.port];

        users.users.kiwix = {
          isSystemUser = true;
          group = "kiwix";
        };
        users.groups.kiwix = {};

        systemd.tmpfiles.rules = ["d ${cfg.dataDir} 0755 kiwix kiwix - -"];

        sops.secrets = {
          "keys/kiwix/cookie-secret" = {};
          # Shared with kanidm's host (services/kanidm.nix), hence hosts/common.
          "keys/kiwix/oauth-client-secret".sopsFile =
            builtins.toString inputs.nix-secrets + "/hosts/common/secrets.yaml";
        };

        systemd.services = {
          kiwix-docs = serve "kiwix-serve for ${docsDomain}" docsBackendPort devdocs;

          # Waits for the first download, which starts it.
          kiwix-wiki = lib.recursiveUpdate (serve "kiwix-serve for ${wikiDomain}" wikiBackendPort ["--library" library "--monitorLibrary"]) {
            unitConfig = {
              ConditionPathExists = library;
              RequiresMountsFor = [cfg.dataDir];
            };
          };

          kiwix-wiki-update = {
            description = "Download the newest releases of the Kiwix books at ${wikiDomain}";
            after = ["network-online.target"];
            wants = ["network-online.target"];
            unitConfig.RequiresMountsFor = [cfg.dataDir];
            serviceConfig = {
              Type = "oneshot";
              User = "kiwix";
              Group = "kiwix";
              WorkingDirectory = cfg.dataDir;
              ExecStart = utils.escapeSystemdExecArgs ([(lib.getExe update)] ++ cfg.wiki.books);
              ExecStartPost = "+${lib.getExe' config.systemd.package "systemctl"} start kiwix-wiki.service";
              ReadWritePaths = [cfg.dataDir];
              Nice = 19;
              IOSchedulingClass = "idle";
              NoNewPrivileges = true;
              PrivateDevices = true;
              PrivateTmp = true;
              ProtectHome = true;
              ProtectSystem = "strict";
            };
          };

          # Hand-rolled like domjudge/sso.nix's: services.oauth2-proxy is microbin's singleton.
          oauth2-proxy-kiwix = {
            description = "oauth2-proxy for Kiwix";
            after = ["network.target" "kanidm.service"];
            wantedBy = ["multi-user.target"];
            serviceConfig = {
              DynamicUser = true;
              LoadCredential = [
                "client-secret:${config.sops.secrets."keys/kiwix/oauth-client-secret".path}"
                "cookie-secret:${config.sops.secrets."keys/kiwix/cookie-secret".path}"
              ];
              # No --redirect-url: it is built from X-Forwarded-Host, so one proxy serves both vhosts.
              # --oidc-email-claim: kanidm persons without a mail address otherwise fail the callback.
              ExecStart = ''
                ${lib.getExe pkgs.oauth2-proxy} \
                  --http-address=127.0.0.1:${toString oauthPort} \
                  --provider=oidc \
                  --oidc-issuer-url=https://auth.lvdar.nl/oauth2/openid/kiwix \
                  --client-id=kiwix \
                  --client-secret-file=%d/client-secret \
                  --cookie-secret-file=%d/cookie-secret \
                  --upstream=static://202 \
                  --oidc-email-claim=preferred_username \
                  --oidc-groups-claim=kiwix_groups \
                  --email-domain=* \
                  --whitelist-domain=${docsDomain} \
                  --whitelist-domain=${wikiDomain} \
                  --reverse-proxy \
                  --trusted-proxy-ip=127.0.0.1/32 \
                  --trusted-proxy-ip=::1/128 \
                  --code-challenge-method=S256 \
                  --skip-provider-button
              '';
              Restart = "on-failure";
              RestartSec = "10s";
            };
            unitConfig = {
              StartLimitIntervalSec = "15min";
              StartLimitBurst = 60;
            };
          };
        };

        systemd.timers.kiwix-wiki-update = {
          wantedBy = ["timers.target"];
          timerConfig = {
            OnActiveSec = "5min";
            OnCalendar = "monthly";
          };
        };

        services.nginx.virtualHosts = let
          vhost = listenPort: backendPort: authQuery: {
            listen = [
              {
                addr = "0.0.0.0";
                port = listenPort;
              }
            ];

            extraConfig = ''
              ${config.cosmos.services.netbird.client.proxyRealIp}
              auth_request /oauth2/auth;
              error_page 401 = @redirectToAuth2ProxyLogin;
            '';

            locations = {
              "/".proxyPass = "http://127.0.0.1:${toString backendPort}";

              "= /oauth2/auth" = {
                proxyPass = "http://127.0.0.1:${toString oauthPort}/oauth2/auth${authQuery}";
                extraConfig = ''
                  auth_request off;
                  proxy_set_header Content-Length "";
                  proxy_pass_request_body off;
                '';
              };

              # Behind the edge $scheme is http; oauth2-proxy builds the callback URL from these.
              "/oauth2/" = {
                proxyPass = "http://127.0.0.1:${toString oauthPort}";
                recommendedProxySettings = false;
                extraConfig = ''
                  auth_request off;
                  proxy_set_header Host $host;
                  proxy_set_header X-Forwarded-Host $host;
                  proxy_set_header X-Forwarded-Proto https;
                  proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
                '';
              };

              "@redirectToAuth2ProxyLogin" = {
                return = "307 https://$host/oauth2/start?rd=https://$host$request_uri";
                extraConfig = "auth_request off;";
              };
            };
          };
        in {
          ${docsDomain} = vhost cfg.docs.port docsBackendPort "";
          # 403 for anyone outside kiwix-wiki-users (contest-users among them).
          ${wikiDomain} = vhost cfg.wiki.port wikiBackendPort "?allowed_groups=kiwix-wiki-users";
        };
      };
    };
  };
}
