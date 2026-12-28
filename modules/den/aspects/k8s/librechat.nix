# k8s.librechat — LibreChat at chat.lvdar.nl on OpenRouter with a standalone MongoDB, login through kanidm, on endeavour's k3s.
{den, ...}: let
  stage = "live";
  live = stage == "live";

  edge = import ./_edge.nix;
  static = import ./_nixidy/static-volume.nix;
  domain =
    if live
    then "chat.lvdar.nl"
    else edge.testDomain "chat";

  # The owners of the data on the host; pinned once the NixOS services are gone.
  librechat = {
    uid = 949;
    gid = 948;
  };
  mongodb = {
    uid = 948;
    gid = 947;
  };

  port = 3080;
  dataDir = "/persist/var/lib/librechat";
  testDir = "/tank/k8s-test/librechat";
  hostPath = vol:
    if live
    then "${dataDir}/${vol}"
    else "${testDir}/${vol}";

  mongoVolume = static.mk "librechat" "mongodb" (
    if live
    then "/persist/var/db/mongodb"
    else "${testDir}/mongodb"
  );

  mongoLabels."app.kubernetes.io/name" = "mongodb";
in {
  den.aspects.k8s.librechat = {
    includes = [den.aspects.services.k3s];

    # SSE streams can't follow a lapsed gate's 302; own OIDC.
    netbird-service = {host, ...}: {
      chat = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    # The first OIDC login becomes LibreChat's ADMIN account.
    kanidm-provision = {
      groups.librechat-users = {
        overwriteMembers = false;
        members = ["lvdar"];
      };

      oauth2.librechat = {
        displayName = "LibreChat";
        basicSecret = "librechat/oauth-client-secret";
        originUrl = ["https://${domain}/oauth/openid/callback"];
        originLanding = "https://${domain}";
        scopeMaps.librechat-users = ["openid" "email" "profile"];
        preferShortUsername = true;
      };
    };

    nixos = {lib, ...}: {
      cosmos.k8s = {
        secrets.librechat.librechat.data = {
          CREDS_KEY = {
            key = "librechat/creds-key";
            generate = {
              rule = "hex";
              length = 32;
            };
          };
          CREDS_IV = {
            key = "librechat/creds-iv";
            generate = {
              rule = "hex";
              length = 16;
            };
          };
          JWT_SECRET = {
            key = "librechat/jwt-secret";
            generate = {
              rule = "hex";
              length = 32;
            };
          };
          JWT_REFRESH_SECRET = {
            key = "librechat/jwt-refresh-secret";
            generate = {
              rule = "hex";
              length = 32;
            };
          };
          OPENID_SESSION_SECRET = {
            key = "librechat/session-secret";
            generate = {
              rule = "hex";
              length = 32;
            };
          };
          OPENID_CLIENT_SECRET = {
            key = "librechat/oauth-client-secret";
          };
          OPENROUTER_KEY.key = "openrouter/api-key";
        };

        isolation.librechat = {
          edge = [port];
          internet = true;
        };

        applications.librechat = {
          templates.webApp.librechat = {
            image = "ghcr.io/librechat-ai/librechat:v0.8.9";
            inherit port;
            hostnames = [domain];
            runAs = librechat;
            envFrom = ["librechat"];
            volumes = {
              data = {
                path = hostPath "data";
                mountPath = "/app/data";
              };
              logs = {
                path = hostPath "logs";
                mountPath = "/app/logs";
              };
              uploads = {
                path = hostPath "uploads";
                mountPath = "/app/uploads";
              };
              images = {
                path = hostPath "images";
                mountPath = "/app/client/public/images";
              };
            };
            env = {
              PORT = toString port;
              LIBRECHAT_LOG_DIR = "/app/logs";
              CONFIG_PATH = "/etc/librechat/librechat.yaml";

              # No database in the URI, so the data lives in mongo's default `test` database.
              MONGO_URI = "mongodb://mongodb.librechat.svc:27017/test";

              DOMAIN_SERVER = "https://${domain}";
              DOMAIN_CLIENT = "https://${domain}";

              # Only kills email signup; OIDC logins still auto-provision.
              ALLOW_REGISTRATION = "false";
              ALLOW_SOCIAL_LOGIN = "true";

              OPENID_CLIENT_ID = "librechat";
              OPENID_ISSUER = "https://auth.lvdar.nl/oauth2/openid/librechat";
              OPENID_SCOPE = "openid profile email";
              OPENID_BUTTON_LABEL = "kanidm";

              # No code default: unset yields redirect_uri ".../${domain}undefined".
              # Must match the kanidm originUrl exactly.
              OPENID_CALLBACK_URL = "/oauth/openid/callback";
              OPENID_USE_PKCE = "true";

              # One replica, Recreate: asserts it so the scheduler arms (else schedule writes 503).
              SCHEDULES_SINGLE_PROCESS = "true";

              # Envoy is the one trusted hop; the visitor address comes from its X-Forwarded-For.
              TRUST_PROXY = "1";
            };
          };

          resources = lib.mkMerge [
            mongoVolume.resources
            {
              configMaps.librechat-config.data."librechat.yaml" = builtins.toJSON {
                version = "1.2.1";
                endpoints.custom = [
                  {
                    name = "OpenRouter";
                    apiKey = "\${OPENROUTER_KEY}";
                    baseURL = "https://openrouter.ai/api/v1";
                    models = {
                      default = ["meta-llama/llama-3-70b-instruct"];
                      fetch = true;
                    };
                  }
                ];
              };

              deployments.librechat.spec.template.spec = {
                containers.librechat.volumeMounts."/etc/librechat" = {
                  name = "config";
                  readOnly = true;
                };
                volumes.config.configMap.name = "librechat-config";
              };

              # Standalone and unauthenticated, as on the host; held on 7.0, the data's FCV:
              # majors upgrade one at a time.
              deployments.mongodb.spec = {
                replicas = 1;
                strategy.type = "Recreate";
                selector.matchLabels = mongoLabels;
                template = {
                  metadata.labels = mongoLabels;
                  spec = {
                    hostUsers = false;
                    securityContext = {
                      runAsUser = mongodb.uid;
                      runAsGroup = mongodb.gid;
                      seccompProfile.type = "RuntimeDefault";
                    };
                    containers.mongodb = {
                      image = "docker.io/library/mongo:7.0.50";
                      args = ["--bind_ip_all"];
                      ports.mongodb.containerPort = 27017;
                      volumeMounts."/data/db".name = "data";
                    };
                    volumes.data.persistentVolumeClaim.claimName = mongoVolume.claim;
                  };
                };
              };

              services.mongodb.spec = {
                selector = mongoLabels;
                ports.mongodb = {
                  port = 27017;
                  targetPort = 27017;
                };
              };
            }
          ];
        };
      };

      users = lib.mkIf live {
        users.librechat = {
          isSystemUser = true;
          inherit (librechat) uid;
          group = "librechat";
        };
        groups.librechat.gid = librechat.gid;
        users.mongodb = {
          isSystemUser = true;
          inherit (mongodb) uid;
          group = "mongodb";
        };
        groups.mongodb.gid = mongodb.gid;
      };

      # The image's upload and image directories; the NixOS service never had them.
      systemd.tmpfiles.rules = lib.mkIf live [
        "d ${dataDir}/uploads 0750 ${toString librechat.uid} ${toString librechat.gid} -"
        "d ${dataDir}/images 0750 ${toString librechat.uid} ${toString librechat.gid} -"
      ];
    };
  };
}
