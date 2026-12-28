# k8s.paperless — document archive with OCR, login through kanidm, on endeavour's k3s.
{den, ...}: let
  stage = "live";
  live = stage == "live";

  edge = import ./_edge.nix;
  media = import ../services/_media.nix;
  domain =
    if live
    then "paperless.lvdar.nl"
    else edge.testDomain "paperless";

  # The owner of the data on the host; pinned once the NixOS service is gone.
  uid = 315;
  port = 8000;

  testDir = "/tank/k8s-test/paperless";
  # Paperless refuses a read-only media root (its start-up check writes a test file), so test runs on a copy.
  mediaDir =
    if live
    then "${media.root}/library/documents"
    else "${testDir}/media";
  consumeDir =
    if live
    then "${media.root}/library/documents-inbox"
    else "${testDir}/consume";

  valkeyLabels."app.kubernetes.io/name" = "valkey";
  fromSecret = name: key: {
    valueFrom.secretKeyRef = {inherit name key;};
  };
in {
  den.aspects.k8s.paperless = {
    includes = [
      den.aspects.services.k3s
      den.aspects.services.media
    ];

    # Own OIDC.
    netbird-service = {host, ...}: {
      paperless = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    kanidm-provision = {
      groups.paperless-users = {
        overwriteMembers = false;
        members = ["lvdar"];
      };

      oauth2.paperless = {
        displayName = "Paperless";
        basicSecret = "paperless/oauth-client-secret";
        # Must match PAPERLESS_SOCIALACCOUNT_PROVIDERS' provider_id ("kanidm").
        originUrl = ["https://${domain}/accounts/oidc/kanidm/login/callback/"];
        originLanding = "https://${domain}";
        scopeMaps.paperless-users = ["openid" "profile" "email"];
        preferShortUsername = true;
      };
    };

    nixos = {lib, ...}: {
      cosmos.k8s = {
        secrets.paperless.paperless.data = {
          PAPERLESS_ADMIN_PASSWORD = {
            key = "paperless/admin-password";
            generate = {
              rule = "alnum";
              length = 32;
            };
          };
          PAPERLESS_SECRET_KEY = {
            key = "paperless/secret-key";
            generate = {
              rule = "alnum";
              length = 64;
            };
          };
          PAPERLESS_AI_LLM_API_KEY.key = "openrouter/api-key";
          OIDC_CLIENT_SECRET = {
            key = "paperless/oauth-client-secret";
          };
        };

        isolation.paperless = {
          edge = [port];
          postgres = true;
          internet = true;
        };

        applications.paperless = {
          templates.webApp.paperless = {
            image = "ghcr.io/paperless-ngx/paperless-ngx:3.5.1";
            inherit port;
            hostnames = [domain];
            # The newest major paperless's Django supports; the host's dump is 16.
            postgres.imageName = "ghcr.io/cloudnative-pg/postgresql:17.12-system-trixie";
            supplementalGroups = [media.gid];
            envFrom = ["paperless"];
            # The image's own directories, so nothing below depends on the stage's host paths.
            volumes = {
              data = {
                path =
                  if live
                  then "/persist/var/lib/paperless"
                  else "${testDir}/data";
                mountPath = "/usr/src/paperless/data";
              };
              media = {
                path = mediaDir;
                mountPath = "/usr/src/paperless/media";
              };
              consume = {
                path = consumeDir;
                mountPath = "/usr/src/paperless/consume";
              };
            };
            env = {
              PAPERLESS_URL = "https://${domain}";
              PAPERLESS_BIND_ADDR = "0.0.0.0";
              PAPERLESS_REDIS = "redis://valkey.paperless.svc:6379";
              PAPERLESS_DBENGINE = "postgresql";

              # Root start, because PAPERLESS_OCR_LANGUAGES installs tesseract's Dutch data with apt at
              # every boot, which a non-root start can't do; the image drops to this uid/gid for the app.
              USERMAP_UID = toString uid;
              USERMAP_GID = toString media.gid;
              PAPERLESS_ADMIN_USER = "admin";

              # Envoy is the one trusted hop.
              PAPERLESS_TRUSTED_PROXIES = "10.42.0.0/16";

              PAPERLESS_TIME_ZONE = "Europe/Amsterdam";
              PAPERLESS_OCR_LANGUAGE = "nld+eng";
              PAPERLESS_OCR_LANGUAGES = "nld";
              PAPERLESS_FILENAME_FORMAT = "{created_year}/{correspondent}/{title}";

              PAPERLESS_APPS = "allauth.socialaccount.providers.openid_connect";
              PAPERLESS_SOCIAL_AUTO_SIGNUP = "true";
              # Auto-signup grants no permissions; without this the first OIDC login gets a bare 403.
              PAPERLESS_SOCIAL_ACCOUNT_DEFAULT_GROUPS = "Users";

              # Suggestions on document view only, not applied during consumption; OUTPUT_LANGUAGE
              # unset: translation breaks name-matching of tags.
              PAPERLESS_AI_ENABLED = "true";
              PAPERLESS_AI_LLM_BACKEND = "openai-like";
              PAPERLESS_AI_LLM_ENDPOINT = "https://openrouter.ai/api/v1";
              PAPERLESS_AI_LLM_MODEL = "anthropic/claude-haiku-5.5";
              # Passed through llama-index into openai-python's create(); only `extra_body`
              # reaches OpenRouter's request body.
              PAPERLESS_AI_LLM_EXTRA_PARAMS = builtins.toJSON {extra_body.provider.zdr = true;};

              # provider_id must match the callback URL's `kanidm`. $(OIDC_CLIENT_SECRET) expands only
              # because env entries render sorted by name, and it sorts before PAPERLESS_*.
              PAPERLESS_SOCIALACCOUNT_PROVIDERS = builtins.toJSON {
                openid_connect = {
                  OAUTH_PKCE_ENABLED = true;
                  APPS = [
                    {
                      provider_id = "kanidm";
                      name = "Kanidm";
                      client_id = "paperless";
                      secret = "$(OIDC_CLIENT_SECRET)";
                      settings.server_url = "https://auth.lvdar.nl/oauth2/openid/paperless/.well-known/openid-configuration";
                    }
                  ];
                };
              };
            };
          };

          resources = {
            deployments.paperless.spec.template.spec.containers.paperless.env = {
              OIDC_CLIENT_SECRET = fromSecret "paperless" "OIDC_CLIENT_SECRET";
              PAPERLESS_DBHOST = fromSecret "paperless-db-app" "host";
              PAPERLESS_DBUSER = fromSecret "paperless-db-app" "username";
              PAPERLESS_DBPASS = fromSecret "paperless-db-app" "password";
              PAPERLESS_DBNAME = fromSecret "paperless-db-app" "dbname";
            };

            # The task broker: nothing in it outlives a restart.
            deployments.valkey.spec = {
              replicas = 1;
              strategy.type = "Recreate";
              selector.matchLabels = valkeyLabels;
              template = {
                metadata.labels = valkeyLabels;
                spec = {
                  hostUsers = false;
                  enableServiceLinks = false;
                  securityContext = {
                    runAsUser = 999;
                    runAsGroup = 999;
                    seccompProfile.type = "RuntimeDefault";
                  };
                  containers.valkey = {
                    image = "docker.io/valkey/valkey:9.2.2";
                    ports.redis.containerPort = 6379;
                  };
                };
              };
            };

            services.valkey.spec = {
              selector = valkeyLabels;
              ports.redis = {
                port = 6379;
                targetPort = 6379;
              };
            };
          };
        };
      };

      users = lib.mkIf live {
        users.paperless = {
          isSystemUser = true;
          inherit uid;
          group = "paperless";
        };
        groups.paperless.gid = uid;
      };

      # The image creates its directories as the mapped user; the NixOS service's rules are gone.
      systemd.tmpfiles.rules = lib.mkIf live [
        "d ${mediaDir} 0775 ${toString uid} ${toString media.gid} -"
        "d ${consumeDir} 0775 ${toString uid} ${toString media.gid} -"
      ];
    };
  };
}
