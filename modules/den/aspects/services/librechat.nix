# services.librechat — LibreChat at chat.lvdar.nl on OpenRouter, plus local ollama models when services.ollama runs on the host.
{
  den,
  inputs,
  ...
}: let
  defaultChatPort = 8084;
in {
  # The first OIDC login becomes LibreChat's ADMIN account.
  den.aspects.services.librechat = {
    includes = [den.aspects.core.sops];

    # SSE streams can't follow a lapsed gate's 302; own OIDC.
    netbird-service = {host, ...}: {
      chat = {
        bearerAuth.enable = false;
        targets = [
          {
            peer = host.name;
            port = defaultChatPort;
          }
        ];
      };
    };

    kanidm-provision = {config, ...}: let
      cfg = config.cosmos.services.librechat;
    in {
      groups.librechat-users = {
        overwriteMembers = false;
        members = ["lvdar"];
      };

      oauth2.librechat = {
        displayName = "LibreChat";
        basicSecret = "keys/librechat/oauth-client-secret";
        originUrl = ["https://${cfg.domain}/oauth/openid/callback"];
        originLanding = "https://${cfg.domain}";
        scopeMaps.librechat-users = ["openid" "email" "profile"];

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

      cfg = config.cosmos.services.librechat;
    in {
      options.cosmos.services.librechat = {
        port = mkOption {
          type = port;
          default = defaultChatPort;
          description = ''
            Open WebUI's port, kept on purpose so the publish path survived
            the switch untouched. Not upstream's 3080, and not 8080 — suwayomi
            holds that on this host, and two services binding one port is an
            activation failure that rolls the whole deploy back.
          '';
        };

        domain = mkOption {
          type = str;
          default = "chat.lvdar.nl";
          description = ''
            Public name. Feeds DOMAIN_SERVER (the OIDC redirect is built from
            it), DOMAIN_CLIENT, and the kanidm originUrl — all of which must
            match what kanidm has registered exactly. A mismatch is rejected
            at the callback, after a successful login, which reads like a bug
            in the IdP rather than a typo in a URL.
          '';
        };
      };

      config = {
        cosmos.services.netbird.client.exposedPorts = [cfg.port];

        # Upstream's binary, not nixpkgs' `mongodb`: SSPL is unfree, so Hydra never caches it and it
        # compiles here for hours. Held on 7.0, the data's FCV: majors upgrade one at a time.
        services.mongodb.package = let
          version = "7.0.48";
        in
          lib.warnIf (lib.versionOlder version pkgs.mongodb.version) ''
            modules/den/aspects/services/librechat.nix: nixpkgs' mongodb is now ${pkgs.mongodb.version}, ahead of the ${version} binary.
            Bump version + hash to the newest 7.0.x (downloads.mongodb.org/current.json); for a new major, raise the FCV first.
          ''
          (pkgs.mongodb-ce.overrideAttrs {
            inherit version;
            src = pkgs.fetchurl {
              url = "https://fastdl.mongodb.org/linux/mongodb-linux-x86_64-ubuntu2204-${version}.tgz";
              hash = "sha256-BBLE4frQriu2UDunnFvcvXGwnIpx4E+Rc/KNQNEBkWs=";
            };
          });

        services.librechat = {
          enable = true;

          enableLocalDB = true;

          env = {
            PORT = cfg.port;

            # Edge-terminated: netbird-proxy dials across the mesh.
            HOST =
              if config.cosmos.networking.edgeTerminated
              then "0.0.0.0"
              else "127.0.0.1";

            DOMAIN_SERVER = "https://${cfg.domain}";
            DOMAIN_CLIENT = "https://${cfg.domain}";

            # Only kills email signup; OIDC logins still auto-provision.
            ALLOW_REGISTRATION = false;

            ALLOW_SOCIAL_LOGIN = true;

            OPENID_CLIENT_ID = "librechat";
            OPENID_ISSUER = "https://auth.lvdar.nl/oauth2/openid/librechat";
            OPENID_SCOPE = "openid profile email";
            OPENID_BUTTON_LABEL = "kanidm";

            # No code default: unset yields redirect_uri ".../chat.lvdar.nlundefined".
            # Must match the kanidm originUrl exactly.
            OPENID_CALLBACK_URL = "/oauth/openid/callback";

            OPENID_USE_PKCE = true;
          };

          # Via systemd LoadCredential, read as root.
          credentials = {
            CREDS_KEY = config.sops.secrets."keys/librechat/creds-key".path;
            CREDS_IV = config.sops.secrets."keys/librechat/creds-iv".path;
            JWT_SECRET = config.sops.secrets."keys/librechat/jwt-secret".path;
            JWT_REFRESH_SECRET = config.sops.secrets."keys/librechat/jwt-refresh-secret".path;
            OPENID_SESSION_SECRET = config.sops.secrets."keys/librechat/session-secret".path;

            # Shared with kanidm's host, hence hosts/common.
            OPENID_CLIENT_SECRET = config.sops.secrets."keys/librechat/oauth-client-secret".path;
            OPENROUTER_KEY = config.sops.secrets."keys/openrouter/api-key".path;
          };

          settings = {
            version = "1.2.1";

            endpoints.custom =
              lib.optional config.services.ollama.enable {
                # ollama ignores the API key; an empty `default` crashes the service at start (Zod).
                name = "Ollama";
                apiKey = "ollama";
                baseURL = "http://127.0.0.1:${toString config.services.ollama.port}/v1";
                models = {
                  default =
                    if config.services.ollama.loadModels != []
                    then config.services.ollama.loadModels
                    else ["llama3.2"];
                  fetch = true;
                };
              }
              ++ [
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
        };

        # Upstream doesn't order after network: OIDC discovery can race the resolver and silently
        # disable login until restart.
        systemd.services.librechat = {
          after = ["network-online.target"];
          wants = ["network-online.target"];
        };

        sops.secrets = {
          "keys/librechat/creds-key" = {};
          "keys/librechat/creds-iv" = {};
          "keys/librechat/jwt-secret" = {};
          "keys/librechat/jwt-refresh-secret" = {};
          "keys/librechat/session-secret" = {};
          "keys/openrouter/api-key" = {};
          # Shared with kanidm's host (services/kanidm.nix), hence hosts/common.
          # Root-owned; handed over as a systemd credential.
          "keys/librechat/oauth-client-secret".sopsFile =
            builtins.toString inputs.nix-secrets + "/hosts/common/secrets.yaml";
        };

        cosmos.system.impermanence.persist.directories = [
          {
            directory = config.services.librechat.dataDir;
            user = "librechat";
            group = "librechat";
            mode = "0750";
          }
          {
            # /var/db, not /var/lib.
            directory = config.services.mongodb.dbpath;
            user = "mongodb";
            group = "mongodb";
            mode = "0750";
          }
        ];
      };
    };
  };
}
