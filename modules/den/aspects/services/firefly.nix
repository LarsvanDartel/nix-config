# services.firefly — Firefly III finance manager with an Enable Banking data importer for bank sync.
{
  den,
  inputs,
  ...
}: let
  # A constant, not an option: the mesh-dns-record entry below must be
  # static or `{host, ...}:` (see services/unbound.nix).
  importerDomain = "firefly-import.lvdar.nl";

  # Option default and netbird-service target (see services/netbird.nix).
  defaultProxyPort = 8097;
in {
  den.aspects.services.firefly = {
    includes = with den.aspects.services; [nginx netbird.client];

    # Published ungated: oauth2-proxy + kanidm is already a full login.
    netbird-service = {host, ...}: {
      firefly = {
        bearerAuth.enable = false;
        targets = [
          {
            peer = host.name;
            port = defaultProxyPort;
          }
        ];
      };
    };

    # Mesh-only, never published, but a real *.lvdar.nl name so nginx can present a
    # browser-trusted cert for Enable Banking's callback redirect.
    mesh-dns-record = {host, ...}: {${importerDomain} = host.meshAddress;};

    kanidm-provision = {config, ...}: let
      cfg = config.cosmos.services.firefly;
    in {
      groups.firefly-users = {
        overwriteMembers = false;
        members = ["lvdar"];
      };

      oauth2.firefly = {
        displayName = "Firefly III";
        basicSecret = "keys/firefly/oauth-client-secret";
        originUrl = "https://${cfg.domain}/oauth2/callback";
        originLanding = "https://${cfg.domain}";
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
      inherit (lib.options) mkOption;
      inherit (lib.types) port str;

      cfg = config.cosmos.services.firefly;
      importerCfg = config.services.firefly-iii-data-importer;
      notify = config.cosmos.system.notifyFailure;

      # config.json is downloaded from the importer's web UI after a manual
      # run and placed here by hand — there is no API to generate one.
      importDir = "${importerCfg.dataDir}/import";

      autoImport = pkgs.writeShellApplication {
        name = "firefly-auto-import";
        runtimeInputs = [pkgs.coreutils pkgs.jq];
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

          # Consumed by the artisan subprocess via `set -a`; shellcheck can't see that,
          # hence a disable per line.
          set -a
          # shellcheck disable=SC2034
          APP_ENV=production
          # shellcheck disable=SC2034
          TZ=Europe/Amsterdam
          # shellcheck disable=SC2034
          FIREFLY_III_URL=https://${cfg.domain}
          # shellcheck disable=SC2034
          IMPORT_DIR_ALLOWLIST=${importDir}
          # The importer defaults to debug: ~20k lines a run.
          # shellcheck disable=SC2034
          LOG_LEVEL=info
          # shellcheck disable=SC2034
          ENABLE_BANKING_APP_ID="$(< "$CREDENTIALS_DIRECTORY/eb-app-id")"
          # shellcheck disable=SC2034
          ENABLE_BANKING_PRIVATE_KEY="$(< "$CREDENTIALS_DIRECTORY/eb-private-key")"
          # shellcheck disable=SC2034
          FIREFLY_III_ACCESS_TOKEN="$(< "$CREDENTIALS_DIRECTORY/access-token")"
          # Each run re-fetches imported transactions; config.json's identifier-based ("cell",
          # external-id) detection skips them, and this keeps those skips out of the exit status.
          # shellcheck disable=SC2034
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
              -d "Enable Banking session status is $status, valid_until $valid_until (~$days_left days left). Re-authorise it from https://${cfg.domain} (Automation > Import data) to keep the automatic import working." \
              "${notify.url}/${notify.topic}"
          fi
        '';
      };

      classifyPy = pkgs.writers.writePython3Bin "firefly-classify" {} (
        builtins.readFile ./_firefly-classify.py
      );

      # Reads the sops files directly when run by hand as root: `sudo firefly-classify --dry-run`.
      classify = pkgs.writeShellApplication {
        name = "firefly-classify";
        runtimeInputs = [pkgs.coreutils];
        text = ''
          cred() {
            if [ -n "''${CREDENTIALS_DIRECTORY:-}" ]; then cat "$CREDENTIALS_DIRECTORY/$1"; else cat "$2"; fi
          }
          FIREFLY_TOKEN="$(cred access-token ${config.sops.secrets."keys/firefly/importer-access-token".path})"
          OPENROUTER_KEY="$(cred openrouter-key ${config.sops.secrets."keys/openrouter/api-key".path})"
          export FIREFLY_TOKEN OPENROUTER_KEY
          export FIREFLY_URL=http://127.0.0.1:${toString cfg.proxyPort}
          export FIREFLY_HOST=${cfg.domain}
          export CLASSIFY_MODEL=${cfg.classifyModel}
          exec ${lib.getExe classifyPy} "$@"
        '';
      };

      phpLocation = {
        socket,
        extraConfig ? "",
        # $request_filename is wrong for prefix locations like /api/ that
        # skip tryFiles (nonexistent <root>/api/v1/...); pass the path instead.
        scriptFilename ? "$request_filename",
      }: {
        extraConfig = ''
          include ${config.services.nginx.package}/conf/fastcgi_params;
          fastcgi_param SCRIPT_FILENAME ${scriptFilename};
          fastcgi_param modHeadersAvailable true;
          fastcgi_pass unix:${socket};

          # Neither app queues work (QUEUE_CONNECTION=sync): an import runs inside its request for
          # over 30 minutes, and nginx's 60s default cuts the client off while it continues.
          fastcgi_read_timeout 3600s;
          fastcgi_send_timeout 3600s;

          ${extraConfig}
        '';
      };
    in {
      options.cosmos.services.firefly = {
        domain = mkOption {
          type = str;
          default = "firefly.lvdar.nl";
        };

        importerPort = mkOption {
          type = port;
          # Not 8096: that is jellyfin's port.
          default = 8098;
          description = ''
            Mesh-facing port for the data importer's own nginx vhost. Not
            proxied through gaia — see the header for why.
          '';
        };

        proxyPort = mkOption {
          type = port;
          default = defaultProxyPort;
          description = ''
            Mesh-facing port nginx serves the main vhost on, and what the
            netbird-service above targets.
          '';
        };

        classifyModel = mkOption {
          type = str;
          default = "anthropic/claude-haiku-5.5";
          description = ''
            OpenRouter model firefly-classify sends uncategorized transactions to.
            It must have a zero-data-retention endpoint with structured outputs.
          '';
        };
      };

      config = {
        services.firefly-iii = {
          enable = true;
          virtualHost = cfg.domain;

          # Custom vhost below: the generated one can't host auth_request.
          enableNginx = false;

          settings = {
            APP_ENV = "production";
            APP_KEY_FILE = config.sops.secrets."keys/firefly/app-key".path;
            TZ = "Europe/Amsterdam";

            DB_CONNECTION = "pgsql";
            DB_DATABASE = "firefly-iii";
            DB_USERNAME = "firefly-iii";

            # gaia terminates TLS; without this Laravel emits http:// links,
            # breaking even the setup wizard's form action.
            TRUSTED_PROXIES = "**";

            AUTHENTICATION_GUARD = "remote_user_guard";
            AUTHENTICATION_GUARD_HEADER = "REMOTE_USER";
            AUTHENTICATION_GUARD_EMAIL = "REMOTE_USER_EMAIL";

            MAIL_MAILER = "smtp";
            # gaia's Stalwart mesh relay offers no auth or STARTTLS; hand-synced with gaia.nix relayClients.
            MAIL_HOST = "gaia.nb.lvdar.nl";
            MAIL_PORT = 2525;
            MAIL_FROM = "firefly@lvdar.nl";
            # Recipient of admin notifications, including Settings ->
            # Notifications' test button; unset, those are silently dropped.
            SITE_OWNER = "lars@lvdar.nl";
          };
        };

        services.firefly-iii-data-importer = {
          enable = true;
          virtualHost = importerDomain;
          enableNginx = false;

          # Firefly matches on IBAN before name, so every merchant paid through one provider
          # IBAN (Adyen, Mollie, Tikkie) would land on whichever account saw that IBAN first.
          package = pkgs.firefly-iii-data-importer.overrideAttrs (old: {
            patches = (old.patches or []) ++ [./_firefly-importer-counterparty-by-name.patch];
          });

          settings = {
            APP_ENV = "production";
            TZ = "Europe/Amsterdam";

            FIREFLY_III_URL = "https://${cfg.domain}";
            FIREFLY_III_ACCESS_TOKEN_FILE = config.sops.secrets."keys/firefly/importer-access-token".path;

            # Hand-synced with Enable Banking's portal: the importer sends the URL it was opened on,
            # so the allowed redirect is https://firefly-import.lvdar.nl:8098/eb-callback (importerPort).
            ENABLE_BANKING_APP_ID_FILE = config.sops.secrets."keys/firefly/enable-banking-app-id".path;
            ENABLE_BANKING_PRIVATE_KEY_FILE = config.sops.secrets."keys/firefly/enable-banking-private-key".path;

            # Web imports skip re-fetched transactions silently instead of listing each as an error.
            IGNORE_DUPLICATE_ERRORS = "true";

            # Lets the auto-import CLI read config.json from importDir.
            IMPORT_DIR_ALLOWLIST = importDir;

            # Defaults to debug.
            LOG_LEVEL = "info";
          };
        };

        # PHP2Shell (CVE-2026-109618/-109619) hardening: pre-auth RCE in upload-progress handling,
        # which neither app uses. A patched PHP is the fix.
        services.phpfpm.pools = lib.genAttrs ["firefly-iii" "firefly-iii-data-importer"] (pool: {
          settings =
            {
              "php_admin_flag[session.upload_progress.enabled]" = "off";
              "php_admin_flag[session.use_strict_mode]" = "on";
            }
            # A web import runs inside its request (see fastcgi_read_timeout); PHP's 30 s
            # default kills it mid-submission with a 500.
            // lib.optionalAttrs (pool == "firefly-iii-data-importer") {
              "php_admin_value[max_execution_time]" = 3600;
            };
        });

        systemd.tmpfiles.rules = [
          "d ${importDir} 0750 firefly-iii-data-importer firefly-iii-data-importer -"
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
              "eb-app-id:${config.sops.secrets."keys/firefly/enable-banking-app-id".path}"
              "eb-private-key:${config.sops.secrets."keys/firefly/enable-banking-private-key".path}"
              "access-token:${config.sops.secrets."keys/firefly/importer-access-token".path}"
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
              "eb-app-id:${config.sops.secrets."keys/firefly/enable-banking-app-id".path}"
              "eb-private-key:${config.sops.secrets."keys/firefly/enable-banking-private-key".path}"
              "ntfy-password:${config.sops.secrets."keys/ntfy/password".path}"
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
              "access-token:${config.sops.secrets."keys/firefly/importer-access-token".path}"
              "openrouter-key:${config.sops.secrets."keys/openrouter/api-key".path}"
            ];
            ExecStart = lib.getExe classify;
          };
        };

        environment.systemPackages = [classify];

        # phpfpm sockets are 0660 to their own group; upstream only adds
        # nginx when enableNginx is on. Otherwise "13: Permission denied".
        users.users.nginx.extraGroups = ["firefly-iii" "firefly-iii-data-importer"];

        services.postgresql = {
          enable = true;
          ensureDatabases = ["firefly-iii"];
          ensureUsers = [
            {
              name = "firefly-iii";
              ensureDBOwnership = true;
            }
          ];
        };

        sops.secrets = {
          "keys/firefly/app-key" = {owner = "firefly-iii";};
          # Shared with kanidm's host (services/kanidm.nix), hence hosts/common.
          "keys/firefly/oauth-client-secret".sopsFile =
            builtins.toString inputs.nix-secrets + "/hosts/common/secrets.yaml";
          "keys/firefly/cookie-secret" = {};
          # Personal Access Token created in Firefly's UI after first SSO login.
          "keys/firefly/importer-access-token" = {owner = "firefly-iii-data-importer";};
          "keys/firefly/enable-banking-app-id".owner = "firefly-iii-data-importer";
          "keys/firefly/enable-banking-private-key".owner = "firefly-iii-data-importer";
          # Shared with librechat and lingarr; firefly-classify sends uncategorized transactions to it.
          "keys/openrouter/api-key" = {};
        };

        # Hand-rolled: services.oauth2-proxy is a singleton used by microbin.nix. --whitelist-domain
        # is required: with an empty list, --reverse-proxy rejects every redirect.
        systemd.services.oauth2-proxy-firefly = {
          description = "oauth2-proxy for Firefly III";
          after = ["network.target" "kanidm.service"];
          wantedBy = ["multi-user.target"];
          serviceConfig = {
            DynamicUser = true;
            LoadCredential = [
              "client-secret:${config.sops.secrets."keys/firefly/oauth-client-secret".path}"
              "cookie-secret:${config.sops.secrets."keys/firefly/cookie-secret".path}"
            ];
            ExecStart = ''
              ${lib.getExe pkgs.oauth2-proxy} \
                --http-address=127.0.0.1:4181 \
                --provider=oidc \
                --oidc-issuer-url=https://auth.lvdar.nl/oauth2/openid/firefly \
                --client-id=firefly \
                --client-secret-file=%d/client-secret \
                --cookie-secret-file=%d/cookie-secret \
                --redirect-url=https://${cfg.domain}/oauth2/callback \
                --upstream=static://202 \
                --email-domain=* \
                --whitelist-domain=${cfg.domain} \
                --set-xauthrequest \
                --reverse-proxy \
                --trusted-proxy-ip=127.0.0.1/32 \
                --trusted-proxy-ip=::1/128 \
                --code-challenge-method=S256 \
                --skip-provider-button
            '';
            Restart = "on-failure";
            # OIDC discovery at startup can race kanidm; see microbin.nix.
            RestartSec = "10s";
          };
          unitConfig = {
            StartLimitIntervalSec = "15min";
            StartLimitBurst = 60;
          };
        };

        services.nginx.virtualHosts.${cfg.domain} = {
          listen = [
            {
              addr = "0.0.0.0";
              port = cfg.proxyPort;
            }
          ];

          # Server-level so the PHP location (tryFiles target) is gated too.
          extraConfig = ''
            ${config.cosmos.services.netbird.client.proxyRealIp}
            auth_request /oauth2/auth;
            error_page 401 = @redirectToAuth2ProxyLogin;
            auth_request_set $auth_user $upstream_http_x_auth_request_user;
            auth_request_set $auth_email $upstream_http_x_auth_request_email;

            proxy_set_header X-Forwarded-Proto https;
            absolute_redirect off;
          '';

          root = "${config.services.firefly-iii.package}/public";
          locations = {
            "/" = {
              tryFiles = "$uri $uri/ /index.php?$query_string";
              index = "index.php";
              extraConfig = "sendfile off;";
            };

            "~ \\.php$" = phpLocation {
              socket = config.services.phpfpm.pools.firefly-iii.socket;
              extraConfig = ''
                fastcgi_param REMOTE_USER $auth_user;
                fastcgi_param REMOTE_USER_EMAIL $auth_email;
              '';
            };

            # The REST API uses Bearer tokens, so it skips the gate; its own fastcgi location, since
            # tryFiles would re-enter the gated "~ \.php$" location.
            "/api/" = phpLocation {
              socket = config.services.phpfpm.pools.firefly-iii.socket;
              scriptFilename = "$document_root/index.php";
              # The one path anonymous requests reach PHP by, and PHP parses multipart first (PHP2Shell).
              # The API never takes multipart: attachment upload reads the raw body.
              extraConfig = ''
                auth_request off;
                if ($http_content_type ~* "multipart/form-data") {
                  return 403;
                }
              '';
            };

            # Hand-written equivalent of oauth2-proxy-nginx.nix, for :4181.
            "= /oauth2/auth" = {
              proxyPass = "http://127.0.0.1:4181/oauth2/auth";
              extraConfig = ''
                auth_request off;
                proxy_set_header X-Scheme https;
                proxy_set_header Content-Length "";
                proxy_pass_request_body off;
              '';
            };

            "/oauth2/" = {
              # No trailing slash: with one, /oauth2/start reaches
              # oauth2-proxy as bare /start and is rejected.
              proxyPass = "http://127.0.0.1:4181";
              extraConfig = ''
                auth_request off;
                proxy_set_header X-Scheme https;
                proxy_set_header X-Auth-Request-Redirect https://$host$request_uri;
              '';
            };

            "@redirectToAuth2ProxyLogin" = {
              return = "307 https://${cfg.domain}/oauth2/start?rd=https://$host$request_uri";
              extraConfig = "auth_request off;";
            };
          };
        };

        cosmos.services.netbird.client.exposedPorts = [cfg.importerPort];

        services.nginx.virtualHosts.${importerDomain} = {
          onlySSL = true;
          useACMEHost = "lvdar.nl";
          listen = [
            {
              addr = "0.0.0.0";
              port = cfg.importerPort;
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
            directory = config.services.firefly-iii.dataDir;
            user = "firefly-iii";
            group = "firefly-iii";
            mode = "0710";
          }
          {
            directory = config.services.firefly-iii-data-importer.dataDir;
            user = "firefly-iii-data-importer";
            group = "firefly-iii-data-importer";
            mode = "0700";
          }
        ];
      };
    };
  };
}
