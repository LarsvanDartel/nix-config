# k8s.firefly — Firefly III behind an oauth2-proxy sidecar on its own CNPG database on endeavour's k3s, with the host's Enable Banking importer, auto-import, consent check and classifier.
{den, ...}: let
  edge = import ./_edge.nix;

  domain = "firefly.lvdar.nl";
  # A constant, not an option: the mesh-dns-record entry below must be
  # static or `{host, ...}:` (see services/unbound.nix).
  importerDomain = "firefly-import.lvdar.nl";
  image = "fireflyiii/core:version-6.7.22";
  port = 8080;
  oauthPort = 4180;
  # The classifier's NodePort on endeavour's address.
  hostPort = 8097;
  # Not 8096: that is jellyfin's port.
  importerPort = 8098;
  # OpenRouter model firefly-classify sends uncategorized transactions to.
  # It must have a zero-data-retention endpoint with structured outputs.
  classifyModel = "anthropic/claude-haiku-5.5";
  uploadDir = "/persist/var/lib/firefly-iii/upload";
  labels."app.kubernetes.io/name" = "firefly";
  fromDb = key: {
    secretKeyRef = {
      name = "firefly-db-app";
      inherit key;
    };
  };
  appEnv = {
    APP_ENV = "production";
    APP_URL = "https://${domain}";
    TZ = "Europe/Amsterdam";

    DB_CONNECTION = "pgsql";
    DB_PORT = "5432";

    # The sidecar terminates auth; the app trusts the proxy's forwarded headers.
    TRUSTED_PROXIES = "**";
    # Header-based login from oauth2-proxy. AUTHENTICATION_GUARD_EMAIL is deliberately unset:
    # its header lookup calls apache_request_headers(), which php-fpm lacks, and it is fatal.
    AUTHENTICATION_GUARD = "remote_user_guard";
    AUTHENTICATION_GUARD_HEADER = "HTTP_X_FORWARDED_USER";

    MAIL_MAILER = "smtp";
    # gaia's Stalwart mesh relay offers no auth or STARTTLS; hand-synced with gaia.nix relayClients.
    MAIL_HOST = "gaia.nb.lvdar.nl";
    MAIL_PORT = "2525";
    MAIL_FROM = "firefly@lvdar.nl";
    # Recipient of admin notifications, including Settings ->
    # Notifications' test button; unset, those are silently dropped.
    SITE_OWNER = "lars@lvdar.nl";

    LOG_CHANNEL = "stdout";
  };
in {
  den.aspects.k8s.firefly = {
    includes = with den.aspects.services; [k3s nginx netbird.client];

    # Published ungated: oauth2-proxy + kanidm is already a full login.
    netbird-service = {host, ...}: {
      firefly = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    # Mesh-only, never published, but a real *.lvdar.nl name so nginx can present a
    # browser-trusted cert for Enable Banking's callback redirect.
    mesh-dns-record = {host, ...}: {${importerDomain} = host.meshAddress;};

    kanidm-provision = {
      groups.firefly-users = {
        overwriteMembers = false;
        members = ["lvdar"];
      };

      oauth2.firefly = {
        displayName = "Firefly III";
        basicSecret = "firefly/oauth-client-secret";
        originUrl = "https://${domain}/oauth2/callback";
        originLanding = "https://${domain}";
        scopeMaps.firefly-users = ["openid" "profile" "email"];
        preferShortUsername = true;
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      importerCfg = config.services.firefly-iii-data-importer;
      notify = config.cosmos.system.notifyFailure;

      # config.json is downloaded from the importer's web UI after a manual
      # run and placed here by hand — there is no API to generate one.
      importDir = "${importerCfg.dataDir}/import";

      autoImport = pkgs.writeShellApplication {
        name = "firefly-auto-import";
        runtimeInputs = [pkgs.coreutils pkgs.jq];
        # The `set -a` assignments reach artisan as env; shellcheck sees them as unused.
        excludeShellChecks = ["SC2034"];
        text = ''
          config="${importDir}/config.json"
          if [ ! -f "$config" ]; then
            echo "No $config yet: run an import once through the web UI, download its" \
                 "configuration there, and place it at that path to enable this timer."
            exit 0
          fi
          # Classic (hash) detection includes the session's account id: a re-authorised session
          # would re-import every transaction as new.
          if [ "$(jq -r '.duplicate_detection_method' "$config")" != cell ]; then
            echo "$config must use identifier-based duplicate detection (cell, external-id)." >&2
            exit 1
          fi

          set -a
          APP_ENV=production
          TZ=Europe/Amsterdam
          FIREFLY_III_URL=https://${domain}
          IMPORT_DIR_ALLOWLIST=${importDir}
          # The importer defaults to debug: ~20k lines a run.
          LOG_LEVEL=info
          ENABLE_BANKING_APP_ID="$(< "$CREDENTIALS_DIRECTORY/eb-app-id")"
          ENABLE_BANKING_PRIVATE_KEY="$(< "$CREDENTIALS_DIRECTORY/eb-private-key")"
          FIREFLY_III_ACCESS_TOKEN="$(< "$CREDENTIALS_DIRECTORY/access-token")"
          # Each run re-fetches imported transactions; config.json's identifier-based ("cell",
          # external-id) detection skips them, and this keeps those skips out of the exit status.
          IGNORE_DUPLICATE_ERRORS=true
          set +a

          exec ${importerCfg.package}/artisan importer:import "$config"
        '';
      };

      # Checks the real consent expiry via the session id in config.json
      # (this Rabobank grant is 90 days, not the 180-day ASPSP maximum).
      checkConsent = pkgs.writeShellApplication {
        name = "firefly-consent-check";
        runtimeInputs = with pkgs; [curl jq openssl coreutils];
        text = ''
          config="${importDir}/config.json"
          if [ ! -f "$config" ]; then
            echo "No $config yet; nothing to check."
            exit 0
          fi

          session_id="$(jq -r '.enable_banking_sessions[0] // empty' "$config")"
          if [ -z "$session_id" ]; then
            echo "config.json has no enable_banking_sessions; nothing to check."
            exit 0
          fi

          app_id="$(cat "$CREDENTIALS_DIRECTORY/eb-app-id")"
          now=$(date +%s)

          b64url() { base64 -w0 | tr '+/' '-_' | tr -d '='; }

          header=$(printf '{"typ":"JWT","alg":"RS256","kid":"%s"}' "$app_id" | b64url)
          payload=$(printf '{"iss":"enablebanking.com","aud":"api.enablebanking.com","iat":%d,"exp":%d}' "$now" "$((now + 300))" | b64url)
          signing_input="''${header}.''${payload}"
          signature=$(printf '%s' "$signing_input" | openssl dgst -sha256 -sign "$CREDENTIALS_DIRECTORY/eb-private-key" | b64url)
          jwt="''${signing_input}.''${signature}"

          response=$(curl -sS --max-time 20 -H "Authorization: Bearer $jwt" \
            "https://api.enablebanking.com/sessions/$session_id")
          valid_until=$(echo "$response" | jq -r '.access.valid_until // empty')
          status=$(echo "$response" | jq -r '.status // empty')

          if [ -z "$valid_until" ]; then
            echo "Could not read session expiry from Enable Banking: $response" >&2
            exit 1
          fi

          days_left=$(( ($(date -d "$valid_until" +%s) - now) / 86400 ))
          echo "session $session_id: status=$status, $days_left day(s) left ($valid_until)"

          # 14 days to re-authorise by hand (browser flow, no headless renewal) before the
          # import silently stops working.
          if [ "$status" != "AUTHORIZED" ] || [ "$days_left" -le 14 ]; then
            password="$(cat "$CREDENTIALS_DIRECTORY/ntfy-password")"
            curl -sS --fail --max-time 20 --retry 3 --retry-all-errors --retry-delay 10 \
              -u "${notify.user}:$password" \
              -H "Title: Firefly III: bank connection needs re-authorising" \
              -H "Priority: default" \
              -H "Tags: bank" \
              -d "Enable Banking session status is $status, valid_until $valid_until (~$days_left days left). Re-authorise it from https://${domain} (Automation > Import data) to keep the automatic import working." \
              "${notify.url}/${notify.topic}"
          fi
        '';
      };

      classifyPy = pkgs.writers.writePython3Bin "firefly-classify" {} (
        builtins.readFile ../services/_firefly-classify.py
      );

      # Reads the sops files directly when run by hand as root: `sudo firefly-classify --dry-run`.
      classify = pkgs.writeShellApplication {
        name = "firefly-classify";
        runtimeInputs = [pkgs.coreutils];
        text = ''
          cred() {
            if [ -n "''${CREDENTIALS_DIRECTORY:-}" ]; then cat "$CREDENTIALS_DIRECTORY/$1"; else cat "$2"; fi
          }
          FIREFLY_TOKEN="$(cred access-token ${config.sops.secrets."firefly/importer-access-token".path})"
          OPENROUTER_KEY="$(cred openrouter-key ${config.sops.secrets."openrouter/api-key".path})"
          export FIREFLY_TOKEN OPENROUTER_KEY
          export FIREFLY_URL=http://${config.cosmos.k8s.nodeAddress}:${toString hostPort}
          export FIREFLY_HOST=${domain}
          export CLASSIFY_MODEL=${classifyModel}
          exec ${lib.getExe classifyPy} "$@"
        '';
      };

      phpLocation = {socket}: {
        extraConfig = ''
          include ${config.services.nginx.package}/conf/fastcgi_params;
          fastcgi_param SCRIPT_FILENAME $request_filename;
          fastcgi_param modHeadersAvailable true;
          fastcgi_pass unix:${socket};

          # The importer's web imports run inside their request for over 30 minutes, and nginx's
          # 60s default cuts the client off while it continues.
          fastcgi_read_timeout 3600s;
          fastcgi_send_timeout 3600s;
        '';
      };
    in {
      cosmos.k8s = {
        secrets.firefly = {
          firefly.data = {
            APP_KEY = {
              key = "firefly/app-key";
              generate = {
                rule = "script";
                script = ''echo "base64:$(openssl rand -base64 32)"'';
              };
            };
            # Multi-line PEM: stored base64 in sops so it survives the JSON template.
            PASSPORT_PRIVATE_KEY = {
              key = "firefly/passport-private-key";
              generate = {
                rule = "script";
                script = "openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 | base64 -w0";
              };
              base64 = true;
            };
            PASSPORT_PUBLIC_KEY = {
              key = "firefly/passport-public-key";
              generate = {
                rule = "script";
                script = ''base64 -d "$deps/firefly__passport-private-key" | openssl pkey -pubout | base64 -w0'';
                dependencies = ["firefly/passport-private-key"];
              };
              base64 = true;
            };
          };
          firefly-oidc.data = {
            client-secret = {
              key = "firefly/oauth-client-secret";
            };
            cookie-secret = {
              key = "firefly/cookie-secret";
              generate = {
                rule = "hex";
                length = 16;
              };
            };
          };
        };

        applications.firefly = {lib, ...}: {
          templates.webApp.firefly = {
            inherit image port;
            hostnames = [];
            runAs = {
              uid = 33;
              gid = 33;
            };
            envFrom = ["firefly"];
            postgres = {};
            env = appEnv;
            volumes.upload = {
              path = uploadDir;
              # Firefly keeps attachments under its own storage/upload.
              mountPath = "/var/www/html/storage/upload";
            };
          };

          resources = {
            deployments.firefly.spec.template.spec.containers = {
              firefly.env = {
                DB_USERNAME.valueFrom = fromDb "username";
                DB_DATABASE.valueFrom = fromDb "dbname";
              };

              # Trusts X-Forwarded-User from its own headers only: --skip-auth-strip-headers (the
              # default) clears it on the /api/ route too.
              oauth2-proxy = {
                image = edge.oauth2ProxyImage;
                args = [
                  "--provider=oidc"
                  "--oidc-issuer-url=https://auth.lvdar.nl/oauth2/openid/firefly"
                  "--client-id=firefly"
                  "--http-address=0.0.0.0:${toString oauthPort}"
                  "--upstream=http://127.0.0.1:${toString port}"
                  "--redirect-url=https://${domain}/oauth2/callback"
                  "--email-domain=*"
                  "--code-challenge-method=S256"
                  "--skip-provider-button"
                  "--pass-user-headers=true"
                  "--skip-auth-route=^/api/"
                  # --whitelist-domain is required: with an empty list, --reverse-proxy rejects every redirect.
                  "--reverse-proxy"
                  "--whitelist-domain=${domain}"
                  "--cookie-secure=true"
                ];
                ports.http.containerPort = oauthPort;
                env = {
                  OAUTH2_PROXY_CLIENT_SECRET.valueFrom.secretKeyRef = {
                    name = "firefly-oidc";
                    key = "client-secret";
                  };
                  OAUTH2_PROXY_COOKIE_SECRET.valueFrom.secretKeyRef = {
                    name = "firefly-oidc";
                    key = "cookie-secret";
                  };
                };
                readinessProbe.httpGet = {
                  path = "/ping";
                  port = oauthPort;
                };
                securityContext = {
                  allowPrivilegeEscalation = false;
                  readOnlyRootFilesystem = true;
                  capabilities.drop = ["ALL"];
                };
              };
            };

            # Routed: the gateway reaches the gate, never the app's own port.
            services.firefly-web.spec = {
              selector = labels;
              ports.http = {
                port = 80;
                targetPort = oauthPort;
              };
            };

            # The classifier's loopback-free path to the gate, on endeavour's address.
            services.firefly-host.spec = {
              type = "NodePort";
              externalTrafficPolicy = "Local";
              selector = labels;
              ports.http = {
                port = hostPort;
                targetPort = oauthPort;
                nodePort = hostPort;
                protocol = "TCP";
              };
            };

            # Firefly's /logout calls RemoteUserGuard::logout(), which does not exist; sign out at the proxy instead.
            httpRoutes.firefly-logout.spec = {
              parentRefs = [edge.parentRef];
              hostnames = [domain];
              rules = [
                {
                  matches = [
                    {
                      path = {
                        type = "Exact";
                        value = "/logout";
                      };
                    }
                  ];
                  filters = [
                    {
                      type = "RequestRedirect";
                      requestRedirect = {
                        path = {
                          type = "ReplaceFullPath";
                          replaceFullPath = "/oauth2/sign_out";
                        };
                        scheme = "https";
                        port = 443;
                        statusCode = 302;
                      };
                    }
                  ];
                }
              ];
            };

            httpRoutes.firefly.spec = {
              parentRefs = [edge.parentRef];
              hostnames = [domain];
              rules = [
                {
                  filters = [
                    {
                      type = "RequestHeaderModifier";
                      requestHeaderModifier.set = [
                        {
                          name = "X-Forwarded-Proto";
                          value = "https";
                        }
                      ];
                    }
                  ];
                  backendRefs = [
                    {
                      name = "firefly-web";
                      port = 80;
                    }
                  ];
                  timeouts.request = "300s";
                }
              ];
            };

            cronJobs.firefly-cron.spec = {
              schedule = "0 3 * * *";
              concurrencyPolicy = "Forbid";
              jobTemplate.spec.template.spec = {
                restartPolicy = "OnFailure";
                hostUsers = false;
                enableServiceLinks = false;
                securityContext = {
                  seccompProfile.type = "RuntimeDefault";
                  runAsUser = 33;
                  runAsGroup = 33;
                };
                containers.cron = {
                  inherit image;
                  command = ["php" "/var/www/html/artisan" "firefly-iii:cron"];
                  env =
                    lib.mapAttrs (_: value: {inherit value;}) appEnv
                    // {
                      DB_HOST.valueFrom = fromDb "host";
                      DB_USERNAME.valueFrom = fromDb "username";
                      DB_PASSWORD.valueFrom = fromDb "password";
                      DB_DATABASE.valueFrom = fromDb "dbname";
                    };
                  envFrom = [{secretRef.name = "firefly";}];
                };
              };
            };
          };
        };
      };

      users.users.nginx.extraGroups = ["firefly-iii-data-importer"];

      sops.secrets = {
        # Personal Access Token created in Firefly's UI after first SSO login.
        "firefly/importer-access-token" = {owner = "firefly-iii-data-importer";};
        "firefly/enable-banking-app-id".owner = "firefly-iii-data-importer";
        "firefly/enable-banking-private-key".owner = "firefly-iii-data-importer";
        # Shared with librechat, paperless and lingarr; firefly-classify sends uncategorized transactions to it.
        "openrouter/api-key" = {};
      };

      services.firefly-iii-data-importer = {
        enable = true;
        virtualHost = importerDomain;
        enableNginx = false;

        # Firefly matches on IBAN before name, so every merchant paid through one provider
        # IBAN (Adyen, Mollie, Tikkie) would land on whichever account saw that IBAN first.
        package = pkgs.firefly-iii-data-importer.overrideAttrs (old: {
          patches =
            (old.patches or [])
            ++ [../services/_firefly-importer-counterparty-by-name.patch]
            # Upstream #13387: incoming own-account transfers are stored in the wrong direction.
            ++ lib.warnIf (lib.versionAtLeast old.version "2.3.12") ''
              modules/den/aspects/k8s/firefly.nix: firefly-iii-data-importer is now ${old.version},
              which fixes upstream #13387; drop _firefly-importer-eb-transfer-direction.patch.
            '' [../services/_firefly-importer-eb-transfer-direction.patch];
        });

        settings = {
          APP_ENV = "production";
          TZ = "Europe/Amsterdam";

          FIREFLY_III_URL = "https://${domain}";
          FIREFLY_III_ACCESS_TOKEN_FILE = config.sops.secrets."firefly/importer-access-token".path;

          # Hand-synced with Enable Banking's portal: the importer sends the URL it was opened on,
          # so the allowed redirect is https://firefly-import.lvdar.nl:8098/eb-callback (importerPort).
          ENABLE_BANKING_APP_ID_FILE = config.sops.secrets."firefly/enable-banking-app-id".path;
          ENABLE_BANKING_PRIVATE_KEY_FILE = config.sops.secrets."firefly/enable-banking-private-key".path;

          # Web imports skip re-fetched transactions silently instead of listing each as an error.
          IGNORE_DUPLICATE_ERRORS = "true";

          # Lets the auto-import CLI read config.json from importDir.
          IMPORT_DIR_ALLOWLIST = importDir;

          # Defaults to debug.
          LOG_LEVEL = "info";
        };
      };

      # A web import runs inside its request (see fastcgi_read_timeout); PHP's 30 s
      # default kills it mid-submission with a 500.
      services.phpfpm.pools.firefly-iii-data-importer.settings."php_admin_value[max_execution_time]" = 3600;

      systemd.tmpfiles.rules = [
        "d ${importDir} 0750 firefly-iii-data-importer firefly-iii-data-importer -"
        "d ${uploadDir} 0700 33 33 -"
      ];

      systemd.services.firefly-auto-import = {
        description = "Re-run Firefly III's saved Enable Banking import";
        after = ["network-online.target" "phpfpm-firefly-iii-data-importer.service"];
        wants = ["network-online.target"];
        serviceConfig = {
          Type = "oneshot";
          User = "firefly-iii-data-importer";
          Group = "firefly-iii-data-importer";
          WorkingDirectory = importerCfg.package;
          ReadWritePaths = [importerCfg.dataDir];
          LoadCredential = [
            "eb-app-id:${config.sops.secrets."firefly/enable-banking-app-id".path}"
            "eb-private-key:${config.sops.secrets."firefly/enable-banking-private-key".path}"
            "access-token:${config.sops.secrets."firefly/importer-access-token".path}"
          ];
          ExecStart = lib.getExe autoImport;
          # NOTHING_WAS_IMPORTED: a day without new bank transactions.
          SuccessExitStatus = [73];
        };
      };

      systemd.timers.firefly-auto-import = {
        description = "Daily automatic Firefly III bank import";
        wantedBy = ["timers.target"];
        timerConfig = {
          OnCalendar = "03:15";
          Persistent = true;
          RandomizedDelaySec = "10min";
        };
      };

      systemd.services.firefly-consent-check = {
        description = "Check Firefly III's Enable Banking session expiry";
        after = ["network-online.target"];
        wants = ["network-online.target"];
        serviceConfig = {
          Type = "oneshot";
          User = "firefly-iii-data-importer";
          Group = "firefly-iii-data-importer";
          LoadCredential = [
            "eb-app-id:${config.sops.secrets."firefly/enable-banking-app-id".path}"
            "eb-private-key:${config.sops.secrets."firefly/enable-banking-private-key".path}"
            "ntfy-password:${config.sops.secrets."ntfy/password".path}"
          ];
          ExecStart = lib.getExe checkConsent;
        };
      };

      systemd.timers.firefly-consent-check = {
        description = "Weekly Firefly III bank consent expiry check";
        wantedBy = ["timers.target"];
        timerConfig = {
          OnCalendar = "weekly";
          Persistent = true;
          RandomizedDelaySec = "1h";
        };
      };

      systemd.services.firefly-classify = {
        description = "Categorize Firefly III transactions that have no category";
        # Follows every timer import; web-UI imports wait for the next one.
        # See docs/src/notes/firefly-classify.md.
        wantedBy = ["firefly-auto-import.service"];
        after = ["firefly-auto-import.service" "network-online.target"];
        wants = ["network-online.target"];
        serviceConfig = {
          Type = "oneshot";
          DynamicUser = true;
          LoadCredential = [
            "access-token:${config.sops.secrets."firefly/importer-access-token".path}"
            "openrouter-key:${config.sops.secrets."openrouter/api-key".path}"
          ];
          ExecStart = lib.getExe classify;
        };
      };

      environment.systemPackages = [classify];

      cosmos.services.netbird.client.exposedPorts = [importerPort];

      services.nginx.virtualHosts.${importerDomain} = {
        onlySSL = true;
        useACMEHost = "lvdar.nl";
        listen = [
          {
            addr = "0.0.0.0";
            port = importerPort;
            ssl = true;
          }
        ];

        root = "${config.services.firefly-iii-data-importer.package}/public";
        locations = {
          "/" = {
            tryFiles = "$uri $uri/ /index.php?$query_string";
            index = "index.php";
            extraConfig = "sendfile off;";
          };

          "~ \\.php$" = phpLocation {socket = config.services.phpfpm.pools.firefly-iii-data-importer.socket;};
        };
      };

      cosmos.system.impermanence.persist.directories = [
        {
          directory = config.services.firefly-iii-data-importer.dataDir;
          user = "firefly-iii-data-importer";
          group = "firefly-iii-data-importer";
          mode = "0700";
        }
      ];
    };
  };
}
