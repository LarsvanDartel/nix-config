# services.arr.jellyseerr — seerr, the media request front-end for users other than the admin.
{den, ...}: let
  inherit (import ./_lib.nix) vpnVhost;
  # Not upstream's 5055: traccar's osmand protocol holds that.
  defaultPort = 4055;
in {
  # Own unit: nixpkgs' runs it under DynamicUser.
  den.aspects.services.arr.jellyseerr = {
    includes = [den.aspects.services.arr];
    netbird-service = {host, ...}: {
      seerr = {
        bearerAuth.enable = false;
        targets = [
          {
            peer = host.name;
            port = defaultPort;
          }
        ];
      };
    };
    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      inherit (lib.options) mkOption mkPackageOption;
      inherit (lib.types) path bool str port;
      inherit (lib.modules) mkIf mkMerge;
      inherit (lib.meta) getExe;
      inherit (lib.lists) optional;
      inherit (lib.strings) removePrefix;
      inherit (lib.attrsets) mapAttrs;
      inherit (builtins) toJSON;

      # jq merges onto settings.json; the file does not exist until first start, so the first boot needs a restart.
      emailPatch = pkgs.writeShellApplication {
        name = "seerr-email-settings";
        runtimeInputs = [pkgs.jq];
        text = ''
          file=${cfg.stateDir}/settings.json
          [ -e "$file" ] || exit 0
          jq --argjson email ${lib.escapeShellArg (toJSON {
            enabled = true;
            options = {
              emailFrom = cfg.email.from;
              senderName = cfg.email.senderName;
              smtpHost = cfg.email.host;
              smtpPort = cfg.email.port;
              # The relay is plain SMTP: without ignoreTls nodemailer upgrades opportunistically.
              secure = false;
              ignoreTls = true;
              requireTls = false;
              allowSelfSigned = false;
            };
          })} '.notifications.agents.email |= (. // {}) * $email' "$file" > "$file.tmp"
          mv "$file.tmp" "$file"
        '';
      };

      cfg-arr = config.cosmos.services.arr;
      cfg = cfg-arr.seerr;
    in {
      options.cosmos.services.arr.seerr = {
        package = mkPackageOption pkgs "seerr" {};
        stateDir = mkOption {
          type = path;
          default = "${cfg-arr.stateDir}/seerr";
        };
        port = mkOption {
          type = port;
          default = defaultPort;
        };
        openFirewall = mkOption {
          type = bool;
          default = !cfg.vpn.enable;
        };
        user = mkOption {
          type = str;
          default = "seerr";
        };
        vpn.enable = mkOption {
          type = bool;
          default = false;
        };
        expose = mkOption {
          type = bool;
          default = false;
        };
        email = mapAttrs (_: mkOption) {
          from = {
            type = str;
            default = "seerr@lvdar.nl";
          };
          senderName = {
            type = str;
            default = "Seerr";
          };
          host = {
            type = str;
            default = "gaia.nb.lvdar.nl";
          };
          port = {
            type = port;
            default = 2525;
          };
        };
      };

      config = {
        cosmos.services.netbird.client.exposedPorts = [cfg.port];

        assertions = [
          {
            assertion = !(cfg.vpn.enable && cfg.expose);
            message = "seerr.vpn.enable conflicts with seerr.expose.";
          }
        ];

        systemd.tmpfiles.rules = ["d '${cfg.stateDir}' 0700 ${cfg.user} root - -"];

        systemd.services.seerr = {
          description = "seerr, a requests manager for Jellyfin";
          after = ["network.target"];
          wantedBy = ["multi-user.target"];
          environment = {
            PORT = toString cfg.port;
            CONFIG_DIRECTORY = cfg.stateDir;
            # Defaults to debug: every scheduled job and synced title.
            LOG_LEVEL = "info";
          };
          serviceConfig = {
            Type = "exec";
            StateDirectory = removePrefix "/var/lib/" cfg.stateDir;
            DynamicUser = false;
            User = cfg.user;
            Group = "seerr";
            ExecStartPre = getExe emailPatch;
            ExecStart = getExe cfg.package;
            Restart = "on-failure";
            ProtectHome = true;
            PrivateTmp = true;
            PrivateDevices = true;
            ProtectHostname = true;
            ProtectClock = true;
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectKernelLogs = true;
            ProtectControlGroups = true;
            NoNewPrivileges = true;
            RestrictRealtime = true;
            RestrictSUIDSGID = true;
            RemoveIPC = true;
            PrivateMounts = true;
            ProtectSystem = "strict";
            ReadWritePaths = [cfg.stateDir];
          };
        };

        users.groups.seerr = {};
        users.users.${cfg.user} = {
          isSystemUser = true;
          group = "seerr";
        };

        networking.firewall.allowedTCPPorts = optional cfg.openFirewall cfg.port;

        services.nginx.virtualHosts = mkMerge [
          (mkIf cfg.expose {
            "seerr.lvdar.nl" = {
              forceSSL = true;
              enableACME = false;
              sslCertificate = "/var/lib/acme/lvdar.nl/fullchain.pem";
              sslCertificateKey = "/var/lib/acme/lvdar.nl/key.pem";
              locations."/" = {
                recommendedProxySettings = true;
                proxyWebsockets = true;
                proxyPass = "http://127.0.0.1:${toString cfg.port}";
              };
            };
          })
          (mkIf cfg.vpn.enable (vpnVhost cfg.port))
        ];

        systemd.services.seerr.vpnConfinement = mkIf cfg.vpn.enable {
          enable = true;
          vpnNamespace = cfg-arr.vpn.name;
        };

        vpnNamespaces.${cfg-arr.vpn.name} = mkIf cfg.vpn.enable {
          portMappings = [
            {
              from = cfg.port;
              to = cfg.port;
            }
          ];
        };
      };
    };
  };
}
