# k8s.microbin — pastebin and small-file drop, public to read; Envoy OIDC (kanidm) gates writes, on endeavour's k3s.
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
  prefix = value: {
    path = {
      type = "PathPrefix";
      inherit value;
    };
  };
  methods = ms: path: map (method: (prefix path) // {inherit method;}) ms;
in {
  den.aspects.k8s.microbin = {
    includes = [den.aspects.services.k3s];

    # Ungated at NetBird: reads are public and Envoy's OIDC gates writes.
    netbird-service = {host, ...}: {
      bin = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    kanidm-provision = {
      groups.microbin-users = {
        overwriteMembers = false;
        members = ["lvdar"];
      };

      # Envoy's OIDC callback; kanidm requires PKCE, which Envoy sends.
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
          microbin-oidc.data.client-secret = {
            key = "microbin/oauth-client-secret";
          };
        };

        isolation.microbin.edge = [port];

        applications.microbin = {lib, ...}: {
          templates.webApp.microbin = {
            image = "danielszabo99/microbin:2.1.4";
            inherit port;
            hostnames = [domain];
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
            };
          };

          resources = {
            # Exact /upload stays gated (creating a pasta); the open "/upload/" prefix would also match it.
            httpRoutes.microbin.spec.rules = lib.mkForce [
              {
                matches = [
                  (prefix "/")
                  {
                    path = {
                      type = "Exact";
                      value = "/upload";
                    };
                  }
                ];
                backendRefs = [
                  {
                    name = "microbin";
                    port = 80;
                  }
                ];
              }
            ];

            # `POST /upload/` also creates a pasta, so the open prefixes are read-only. The auth forms
            # are POSTs that only reveal a pasta the visitor already has the password for.
            httpRoutes.microbin-public.spec = {
              parentRefs = [edge.parentRef];
              hostnames = [domain];
              rules = [
                {
                  matches = lib.concatMap (methods ["GET" "HEAD"]) readPaths ++ lib.concatMap (methods ["GET" "HEAD" "POST"]) formPaths;
                  backendRefs = [
                    {
                      name = "microbin";
                      port = 80;
                    }
                  ];
                }
              ];
            };

            securityPolicies.microbin.spec = {
              targetRefs = [
                {
                  group = "gateway.networking.k8s.io";
                  kind = "HTTPRoute";
                  name = "microbin";
                }
              ];
              oidc = {
                # Static endpoints: nothing breaks when discovery is down.
                provider = {
                  issuer = "https://auth.lvdar.nl/oauth2/openid/microbin";
                  authorizationEndpoint = "https://auth.lvdar.nl/ui/oauth2";
                  tokenEndpoint = "https://auth.lvdar.nl/oauth2/token";
                };
                clientID = "microbin";
                clientSecret.name = "microbin-oidc";
                redirectURL = "https://${domain}/oauth2/callback";
                logoutPath = "/oauth2/logout";
              };
            };
          };
        };
      };
    };
  };
}
