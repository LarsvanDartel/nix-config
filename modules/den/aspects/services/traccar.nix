# services.traccar — GPS tracking server (H2 db, OIDC via kanidm).
{
  inputs,
  lib,
  ...
}: let
  # Option default and netbird-service targets (see services/netbird.nix).
  defaultPort = 8082;
  protocolPorts = {
    osmand = 5055;
    # Jimi IoT / Concox (JM-LL01 and other LL-series asset trackers).
    gt06 = 5023;
  };
in {
  den.aspects.services.traccar = {
    netbird-service = {host, ...}:
      {
        # XHR and the Manager app can't follow a gate redirect.
        traccar = {
          bearerAuth.enable = false;
          targets = [
            {
              peer = host.name;
              port = defaultPort;
            }
          ];
        };
      }
      # One L4 listener per decoder; it reaches the decoder only when that
      # protocol is in cosmos.services.traccar.protocols.
      // lib.mapAttrs' (name: port:
        lib.nameValuePair "traccar-${name}" {
          mode = "tcp";
          listenPort = port;
          bearerAuth.enable = false;
          targets = [
            {
              peer = host.name;
              inherit port;
            }
          ];
        })
      protocolPorts;

    kanidm-provision = {
      groups = {
        traccar-users = {
          overwriteMembers = false;
          members = ["lvdar"];
        };
        traccar-admin.members = ["lvdar"];
      };
      oauth2.traccar = {
        displayName = "Traccar";
        basicSecret = "keys/traccar/oauth-client-secret";
        allowInsecureClientDisablePkce = true;
        originUrl = ["https://traccar.lvdar.nl/api/session/openid/callback" "org.traccar.manager://api/session/openid/callback"];
        originLanding = "https://traccar.lvdar.nl";
        scopeMaps.traccar-users = ["openid" "profile" "email" "traccar_groups"];
        claimMaps.traccar_groups = {
          joinType = "array";
          valuesByGroup = {
            traccar-users = ["traccar"];
            traccar-admin = ["traccar_admin"];
          };
        };
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.types) attrsOf bool port listOf enum;
      inherit (lib.modules) mkIf;
      inherit (lib.strings) concatMapStringsSep concatStringsSep toUpper;
      inherit (lib.attrsets) mapAttrsToListRecursive mapAttrsRecursive recursiveUpdate;
      inherit (lib.meta) getExe;

      cfg = config.cosmos.services.traccar;
      stateDirectory = "/var/lib/traccar";
      configFilePath = "${stateDirectory}/config.xml";

      # JDK 21 never offers post-quantum TLS; 25.0.5+ offers X25519MLKEM768 (JDK-8377391).
      traccar =
        lib.warnIf (lib.versionAtLeast pkgs.jdk_headless.version "25.0.5") ''
          modules/den/aspects/services/traccar.nix: nixpkgs' jdk_headless is now ${pkgs.jdk_headless.version},
          which offers post-quantum TLS; drop the jdk25_headless override.
        ''
        (pkgs.traccar.override {
          jdk_headless = pkgs.jdk25_headless;
          # jlink must be at least as new as the jmods it reads.
          jre_minimal = pkgs.jre_minimal.override {jdkOnBuild = pkgs.buildPackages.jdk25_headless;};
        });

      mapLeafs = mapAttrsRecursive (
        path: value: "<entry key='${lib.concatStringsSep "." path}'>${value}</entry>"
      );

      mkConfigEntry = config: lib.collect builtins.isString (mapLeafs config);

      mkConfig = configurationOptions:
        pkgs.writeText "traccar.xml" ''
          <?xml version='1.0' encoding='UTF-8'?>
          <!DOCTYPE properties SYSTEM 'http://java.sun.com/dtd/properties.dtd'>
          <properties>
              ${builtins.concatStringsSep "\n" (mkConfigEntry configurationOptions)}
          </properties>
        '';

      toPlaceHolder = path: "@${concatMapStringsSep "_" toUpper path}@";

      addSecretPlaceholders = settings: secrets:
        recursiveUpdate settings (mapAttrsRecursive (path: _: toPlaceHolder path) secrets);

      generateConfig = settings: secrets:
        pkgs.writeShellScriptBin "traccar-generate-config" ''
          set -euo pipefail
          umask 077

          install -d -m 750 -o traccar -g traccar "${stateDirectory}"
          install -m 600 -o traccar -g traccar "${mkConfig (addSecretPlaceholders settings secrets)}" "${configFilePath}"

          ${concatStringsSep "\n" (mapAttrsToListRecursive (path: value: ''
              ${pkgs.replace-secret}/bin/replace-secret \
                "${toPlaceHolder path}" \
                "${value}" \
                ${configFilePath}
            '')
            secrets)}
        '';

      selectedPorts = map (p: protocolPorts.${p}) cfg.protocols;

      settings = {
        protocol = lib.genAttrs cfg.protocols (name: {port = toString protocolPorts.${name};});
        database = {
          driver = "org.h2.Driver";
          password = "";
          url = "jdbc:h2:${stateDirectory}/traccar";
          user = "sa";
        };
        logger = {
          console = "true";
          level = "info";
        };
        web = {
          port = toString cfg.port;
          url = "https://traccar.lvdar.nl";
          override = "${stateDirectory}/override";
          showUnknownDevices = "true";
        };
        # Without it a device's processing.copyAttributes (set in the UI) is silently ignored.
        processing.copyAttributes.enable = "true";
        notificator.types = "traccar,web,mail,command";
        # gaia's Stalwart mesh relay offers no auth or STARTTLS; hand-synced with gaia.nix relayClients.
        mail.smtp = {
          host = "gaia.nb.lvdar.nl";
          port = "2525";
          from = "traccar@lvdar.nl";
        };
        openid = {
          force = "true";
          clientId = "traccar";
          issuerUrl = "https://auth.lvdar.nl/oauth2/openid/traccar";
          groupsClaimName = "traccar_groups";
          allowGroup = "traccar";
          adminGroup = "traccar_admin";
          # Else a first OpenID login fails "Registration disabled". allowGroup still gates it; the
          # server-wide registration toggle would open anonymous sign-up.
          allowRegistration = "true";
        };
      };

      secrets = {
        openid.clientSecret = config.sops.secrets."keys/traccar/oauth-client-secret".path;
        notificator.traccar.key = config.sops.secrets."keys/traccar/notifications-key".path;
      };
    in {
      options.cosmos.services.traccar = {
        port = mkOption {
          type = port;
          default = defaultPort;
        };
        openFirewall = mkOption {
          type = bool;
          default = !cfg.expose;
        };
        expose = mkOption {
          type = bool;
          default = false;
        };
        protocols = mkOption {
          type = listOf (enum (builtins.attrNames protocolPorts));
          default = [];
        };
        # Read-only, so that something feeding positions in from the same host
        # can look the decoder port up rather than repeat the number and drift.
        protocolPorts = mkOption {
          type = attrsOf port;
          readOnly = true;
          internal = true;
          default = protocolPorts;
        };
      };

      config = {
        cosmos.services.netbird.client.exposedPorts = [cfg.port] ++ selectedPorts;

        cosmos.system.impermanence.persist.directories = [
          {
            directory = stateDirectory;
            user = "traccar";
            group = "traccar";
            mode = "0750";
          }
        ];

        users.users.traccar = {
          isSystemUser = true;
          group = "traccar";
        };
        users.groups.traccar = {};

        sops.secrets = {
          # Shared with kanidm's host (services/kanidm.nix), hence hosts/common.
          "keys/traccar/oauth-client-secret" = {
            owner = "traccar";
            sopsFile = builtins.toString inputs.nix-secrets + "/hosts/common/secrets.yaml";
          };
          "keys/traccar/notifications-key".owner = "traccar";
        };

        networking.firewall = mkIf cfg.openFirewall {
          allowedTCPPorts = [cfg.port] ++ selectedPorts;
          allowedUDPPorts = selectedPorts;
        };

        systemd.services.traccar = {
          enable = true;
          description = "Traccar";
          after = ["network-online.target"];
          wantedBy = ["multi-user.target"];
          wants = ["network-online.target"];
          serviceConfig = {
            User = "traccar";
            Group = "traccar";
            WorkingDirectory = "${traccar}";
            ExecStartPre = ["${generateConfig settings secrets}/bin/traccar-generate-config"];
            ExecStart = "${getExe traccar} ${configFilePath}";
            LockPersonality = true;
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
            ProtectSystem = "strict";
            Restart = "on-failure";
            RestartSec = 10;
            RestrictRealtime = true;
            RestrictSUIDSGID = true;
            StateDirectory = "traccar";
            SuccessExitStatus = 143;
            Type = "simple";
          };
        };

        services = {
          nginx.virtualHosts = mkIf (cfg.expose && !config.cosmos.networking.edgeTerminated) {
            "traccar.lvdar.nl" = {
              forceSSL = true;
              enableACME = false;
              sslCertificate = "/var/lib/acme/lvdar.nl/fullchain.pem";
              sslCertificateKey = "/var/lib/acme/lvdar.nl/key.pem";
              locations."/".proxyPass = "http://127.0.0.1:${toString cfg.port}";
            };
          };
        };
      };
    };
  };
}
