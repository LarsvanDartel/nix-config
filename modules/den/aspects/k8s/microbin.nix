# k8s.microbin — pastebin and small-file drop, public to read; oauth2-proxy (kanidm) gates writes, on endeavour's k3s.
{den, ...}: let
  stage = "live";
  live = stage == "live";

  edge = import ./_edge.nix;
  domain =
    if live
    then "bin.lvdar.nl"
    else edge.testDomain "bin";

  port = 8080;

  # Prefixes that stay open without login, as the nginx allow-list did.
  readPaths = ["/p/" "/u/" "/url/" "/raw/" "/qr/" "/file/" "/secure_file/" "/archive/" "/static/" "/upload/"];
  formPaths = ["/auth/" "/auth_raw/" "/auth_file/"];
  # `POST /upload/` also creates a pasta, so the read prefixes are read-only; exact /upload matches none.
  # The auth forms are POSTs that only reveal a pasta the visitor already has the password for.
  openRoutes = methods: paths: builtins.concatMap (path: map (method: "${method}=^${path}") methods) paths;
in {
  den.aspects.k8s.microbin = {
    includes = [den.aspects.services.k3s];

    # Reads are public; the sidecar's login gates writes.
    tls-passthrough = {host, ...}: edge.passthrough host [domain];

    kanidm-provision = {
      groups.microbin-users = {
        overwriteMembers = false;
        members = ["lvdar"];
      };

      # oauth2-proxy's callback, with PKCE as kanidm requires.
      oauth2.microbin = {
        displayName = "MicroBin";
        basicSecret = "microbin/oauth-client-secret";
        originUrl = ["https://${domain}/oauth2/callback"];
        originLanding = "https://${domain}";
        scopeMaps.microbin-users = ["openid" "profile" "email"];
        preferShortUsername = true;
      };
    };

    nixos = {lib, ...}: {
      # The owner of the data on the host, pinned now that no NixOS module declares it.
      users = lib.mkIf live {
        users.microbin = {
          isSystemUser = true;
          uid = 956;
          group = "microbin";
        };
        groups.microbin.gid = 955;
      };

      cosmos.k8s = {
        secrets.microbin = {
          microbin.data.MICROBIN_ADMIN_PASSWORD = {
            key = "microbin/admin-password";
            generate = {
              rule = "alnum";
              length = 32;
            };
          };
          microbin-oidc.data = {
            client-secret.key = "microbin/oauth-client-secret";
            cookie-secret = {
              key = "microbin/cookie-secret";
              generate = {
                rule = "hex";
                length = 16;
              };
            };
          };
        };

        tls.microbin.microbin = {
          upstreams.${domain} = port;
          login = {
            clientID = "microbin";
            secret = "microbin-oidc";
            skipRoutes = openRoutes ["GET" "HEAD"] readPaths ++ openRoutes ["GET" "HEAD" "POST"] formPaths;
          };
        };

        isolation.microbin = {
          edge = [8443];
          gaia = true;
        };

        applications.microbin = {
          templates.webApp.microbin = {
            image = "danielszabo99/microbin:2.1.4";
            inherit port;
            runAs = {
              uid = 956;
              gid = 955;
            };
            envFrom = ["microbin"];
            volumes.data = {
              path =
                if live
                then "/persist/var/lib/microbin/microbin_data"
                else "/tank/k8s-test/microbin/data";
              mountPath = "/app/microbin_data";
            };
            env = {
              MICROBIN_PORT = toString port;
              # MicroBin builds the copy, QR and raw links from this, not from the request.
              MICROBIN_PUBLIC_PATH = "https://${domain}";
              MICROBIN_ADMIN_USERNAME = "lvdar";

              # Caps unencrypted uploads: stored files are served to anyone with the link.
              MICROBIN_MAX_FILE_SIZE_UNENCRYPTED_MB = "256";

              # /list and /pastalist still answer 200 (empty) with this off.
              MICROBIN_LIST_SERVER = "false";

              # Never flip: IDs are decoded per this setting, breaking existing links.
              MICROBIN_HASH_IDS = "true";

              MICROBIN_ENCRYPTION_CLIENT_SIDE = "true";
              MICROBIN_ENABLE_BURN_AFTER = "true";
              MICROBIN_HIGHLIGHTSYNTAX = "true";
              MICROBIN_QR = "true";
              MICROBIN_DISABLE_UPDATE_CHECKING = "true";
              MICROBIN_DISABLE_TELEMETRY = "true";
            };
          };
        };
      };
    };
  };
}
