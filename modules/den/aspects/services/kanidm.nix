# services.kanidm — identity provider, provisioning the groups and OAuth2 clients every app declares.
{den, ...}: let
  inherit (den.lib.policy) pipe;

  # Not a netbird-service: gaia passes auth.lvdar.nl through to here
  # (cosmos.services.netbird.oidc.idp).
  port = 8443;
  gaia = den.hosts.x86_64-linux.gaia;
in {
  # Entries take services.kanidm.provision.{groups,systems.oauth2} values and `posixGroups.<group> = <gid or null>`; a confidential
  # client names a sops key as `basicSecret`, read from the host's own secrets file.
  den.quirks.kanidm-provision.description = "kanidm groups, their POSIX gids and OAuth2 clients, provisioned wherever kanidm runs";

  # den reads these argument names; deadnix must not strip them.
  # deadnix: skip
  den.policies.kanidm-provision = {host, ...}: [
    (pipe.from "kanidm-provision" [
      (pipe.collectAll (
        # deadnix: skip
        {host, ...}: true
      ))
    ])
  ];

  den.aspects.services.kanidm = {
    # Only the kanidm host collects: a fleet-wide collect on every host would
    # make each host's evaluation pull in every other host's config.
    includes = [den.policies.kanidm-provision den.aspects.services.app-ingress];

    nixos = {
      config,
      lib,
      pkgs,
      kanidm-provision,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.types) bool;
      inherit (lib.modules) mkIf mkForce mkMerge;
      inherit (lib.attrsets) filterAttrs mapAttrs mapAttrs' nameValuePair optionalAttrs;

      cfg = config.cosmos.services.kanidm;
      secretName = client: "kanidm/oauth2/${client}";

      confidential = entry: filterAttrs (_: c: c ? basicSecret) (entry.oauth2 or {});

      toProvision = entry: {
        groups = entry.groups or {};
        systems.oauth2 =
          mapAttrs (
            name: client:
              removeAttrs client ["basicSecret"]
              // optionalAttrs (client ? basicSecret) {
                basicSecretFile = config.sops.secrets.${secretName name}.path;
              }
          )
          (entry.oauth2 or {});
      };

      toSecrets = entry:
        mapAttrs' (name: client:
          nameValuePair (secretName name) {
            key = client.basicSecret;
            generate = {
              rule = "hex";
              length = 32;
            };
            owner = "kanidm";
            # Provisioning runs in kanidm's ExecStartPost.
            restartUnits = ["kanidm.service"];
          })
        (confidential entry);

      posixGroups = lib.foldl' (acc: entry: acc // (entry.posixGroups or {})) {} kanidm-provision;
    in {
      options.cosmos.services.kanidm.expose = mkOption {
        type = bool;
        default = false;
      };

      config = {
        cosmos.services.netbird.client.exposedPorts = [port];
        cosmos.services.app-ingress.names."auth.lvdar.nl".https = "127.0.0.1:${toString port}";

        cosmos.system.impermanence.persist.directories = [
          {
            directory = "/var/lib/kanidm";
            user = "kanidm";
            group = "kanidm";
            mode = "0750";
          }
        ];

        sops.secrets = mkMerge ([
            {
              "kanidm/admin-password" = {
                owner = "kanidm";
                generate = {
                  rule = "alnum";
                  length = 48;
                };
              };
              "kanidm/idm-admin-password" = {
                owner = "kanidm";
                generate = {
                  rule = "alnum";
                  length = 48;
                };
              };
              # Token of the hand-created `mail-sender` service account (idm_message_senders
              # only): provisioning cannot make service accounts or tokens.
              "kanidm/mail-sender-token" = {};
            }
          ]
          ++ map toSecrets kanidm-provision);

        # kanidmd only queues mail; this sends it. It requires TLS to the relay, hence mesh-relay-tls,
        # hand-synced with services/stalwart.nix and gaia.nix relayClients.
        sops.templates."kanidm-mail-sender.toml" = {
          content = ''
            token = "${config.sops.placeholder."kanidm/mail-sender-token"}"
            instance_display_name = "lvdar.nl"
            instance_url = "https://auth.lvdar.nl"
            mail_from_address = "auth@lvdar.nl"
            mail_reply_to_address = "lars@lvdar.nl"
            mail_relay = "smtps://mail-relay.lvdar.nl:2465"
            # Default */5: every poll logs on both ends and crosses gaia's
            # nginx, ~150k lines a day. Mail here is resets, fine at 30 s.
            schedule = "*/30 * * * * * *"
          '';
          # Root-owned and group-readable: the sender warns about a config
          # owned by its own uid.
          group = "kanidm-mail-sender";
          mode = "0440";
          restartUnits = ["kanidm-mail-sender.service"];
        };

        users.users.kanidm-mail-sender = {
          isSystemUser = true;
          group = "kanidm-mail-sender";
        };
        users.groups.kanidm-mail-sender = {};

        systemd.services.kanidm-mail-sender = {
          description = "kanidm outbound mail queue sender";
          after = ["kanidm.service" "network-online.target"];
          wants = ["network-online.target"];
          wantedBy = ["multi-user.target"];
          serviceConfig = {
            ExecStart = lib.escapeShellArgs [
              "${config.services.kanidm.package}/bin/kanidm-mail-sender"
              "--client-config"
              (pkgs.writeText "kanidm-mail-sender-client.toml" ''
                uri = "https://auth.lvdar.nl"
              '')
              "--mail-sender-config"
              config.sops.templates."kanidm-mail-sender.toml".path
            ];
            # Its default `kanidm_mail_sender=info` logs every poll twice;
            # failures are errors either way.
            Environment = "RUST_LOG=kanidm_client=warn,kanidm_mail_sender=warn";
            User = "kanidm-mail-sender";
            Group = "kanidm-mail-sender";
            Restart = "on-failure";
            RestartSec = "10s";
            NoNewPrivileges = true;
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateTmp = true;
          };
        };

        # kanidm-provision cannot set POSIX attributes. kanidm is active only after its ExecStartPost provisioned the groups.
        systemd.services.kanidm-posix-groups = mkIf (posixGroups != {}) {
          description = "POSIX attributes of provisioned kanidm groups";
          after = ["kanidm.service"];
          requires = ["kanidm.service"];
          partOf = ["kanidm.service"];
          wantedBy = ["kanidm.service"];
          environment =
            {
              KANIDM_URL = config.services.kanidm.provision.instanceUrl;
              KANIDM_NAME = "idm_admin";
              # The CLI creates ~/.cache even with a token path set; kanidm's home is /var/empty.
              HOME = "/run/kanidm-posix-groups";
              KANIDM_TOKEN_CACHE_PATH = "/run/kanidm-posix-groups/tokens";
              RUST_LOG = "error";
            }
            // optionalAttrs config.services.kanidm.provision.acceptInvalidCerts {
              KANIDM_ACCEPT_INVALID_CERTS = "true";
            };
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            User = "kanidm";
            Group = "kanidm";
            RuntimeDirectory = "kanidm-posix-groups";
          };
          script = let
            kanidm = "${config.services.kanidm.package}/bin/kanidm";
          in ''
            KANIDM_PASSWORD="$(< ${config.services.kanidm.provision.idmAdminPasswordFile})" ${kanidm} login
            ${lib.concatStrings (lib.mapAttrsToList (name: gidNumber: ''
                ${kanidm} group posix set ${lib.escapeShellArg name}${lib.optionalString (gidNumber != null) " --gidnumber ${toString gidNumber}"}
              '')
              posixGroups)}
          '';
        };

        users.users.kanidm.extraGroups = ["acme"];

        # Its own name only: the wildcard would let browsers send other apps' requests to kanidm.
        security.acme.certs."auth.lvdar.nl".postRun = "systemctl try-restart kanidm.service";

        services.kanidm = {
          package = pkgs.kanidmWithSecretProvisioning_1_12;
          server = {
            enable = true;
            settings = {
              domain = "lvdar.nl";
              origin = "https://auth.lvdar.nl";
              tls_chain = "/var/lib/acme/auth.lvdar.nl/fullchain.pem";
              tls_key = "/var/lib/acme/auth.lvdar.nl/key.pem";

              # Under edge termination gaia dials peer:8443 over the mesh;
              # firewall limits 8443 to wt0.
              bindaddress =
                if config.cosmos.networking.edgeTerminated
                then "[::]:${toString port}"
                else "127.0.0.1:${toString port}";

              # Trusting the wrong hop lets clients forge their IP (kanidm rate-limits per source).
              # A trusted address must send the PROXY header, so only gaia's is listed.
              http_client_address_info =
                if config.cosmos.networking.edgeTerminated
                then {proxy-v1 = ["${gaia.meshAddress}/32" "${gaia.meshAddress6}/128" "${config.cosmos.services.app-ingress.localSource}/32"];}
                else {x-forward-for = ["127.0.0.1"];};

              # Upstream's default is a derivation the null filter recurses into, tripping deprecated-attr
              # warnings fatal under abort-on-warn. Revisit if server.entryManagement.migrations is used.
              migration_path = mkForce (toString (pkgs.linkFarm "kanidm-entry-management" []));
            };
          };

          provision = mkMerge ([
              {
                enable = true;
                adminPasswordFile = config.sops.secrets."kanidm/admin-password".path;
                idmAdminPasswordFile = config.sops.secrets."kanidm/idm-admin-password".path;

                persons.lvdar = {
                  displayName = "lvdar";
                  mailAddresses = ["lars@lvdar.nl"];
                };

                groups.users.members = ["lvdar"];
              }
            ]
            ++ map toProvision kanidm-provision);
        };

        # kanidm still serves HTTPS on 8443 itself with its own certificate.
        services.nginx.virtualHosts = mkIf (cfg.expose && !config.cosmos.networking.edgeTerminated) {
          "auth.lvdar.nl" = {
            forceSSL = true;
            enableACME = false;
            sslCertificate = "/var/lib/acme/lvdar.nl/fullchain.pem";
            sslCertificateKey = "/var/lib/acme/lvdar.nl/key.pem";
            locations."/".proxyPass = "https://127.0.0.1:${toString port}";
          };
        };
      };
    };
  };
}
