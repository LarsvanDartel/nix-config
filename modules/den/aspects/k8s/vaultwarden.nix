# k8s.vaultwarden — Bitwarden-compatible password vault, login only through kanidm SSO, on endeavour's k3s.
{den, ...}: let
  stage = "live";
  live = stage == "live";

  edge = import ./_edge.nix;
  domain =
    if live
    then "vault.lvdar.nl"
    else edge.testDomain "vault";

  # The owner of the data on the host; pinned once the NixOS service is gone.
  uid = 946;
  port = 8222;
  dataDir = "/persist/var/lib/vaultwarden";
  backupDir = "/persist/var/backup/vaultwarden";
in {
  den.aspects.k8s.vaultwarden = {
    includes = [den.aspects.services.k3s];

    # Bitwarden clients authenticate to the API themselves and can't
    # follow the gate's redirect; kanidm SSO is the login.
    netbird-service = {host, ...}: {
      vault = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    kanidm-provision = {
      # The only signup gate (SSO_ONLY below).
      groups.vaultwarden-users = {
        overwriteMembers = false;
        members = ["lvdar"];
      };
      oauth2.vaultwarden = {
        displayName = "Vaultwarden";
        # Bitwarden clients go through vaultwarden's own callback, so this is
        # the only redirect kanidm ever sees.
        originUrl = ["https://${domain}/identity/connect/oidc-signin"];
        originLanding = "https://${domain}";
        basicSecret = "vaultwarden/oauth-client-secret";
        preferShortUsername = true;
        scopeMaps.vaultwarden-users = ["openid" "profile" "email"];
      };
    };

    nixos = {
      lib,
      pkgs,
      ...
    }: {
      cosmos.k8s = {
        # Hex only: vaultwarden URL-encodes it for Basic auth and kanidm compares it undecoded.
        secrets.vaultwarden.vaultwarden.data.SSO_CLIENT_SECRET = {
          key = "vaultwarden/oauth-client-secret";
        };

        isolation.vaultwarden = {
          edge = [port];
          mail = true;
          internet = true;
        };

        applications.vaultwarden = {
          templates.webApp.vaultwarden = {
            image = "vaultwarden/server:1.37.5";
            inherit port;
            hostnames = [domain];
            runAs = {
              inherit uid;
              gid = uid;
            };
            envFrom = ["vaultwarden"];
            volumes.data = {
              path =
                if live
                then dataDir
                else "/tank/k8s-test/vaultwarden/data";
              mountPath = "/data";
            };
            env = {
              DOMAIN = "https://${domain}";
              ROCKET_PORT = toString port;

              # No ADMIN_TOKEN: the /admin page stays disabled.
              SIGNUPS_ALLOWED = "false";

              SSO_ENABLED = "true";
              SSO_ONLY = "true";
              SSO_AUTHORITY = "https://auth.lvdar.nl/oauth2/openid/vaultwarden";
              SSO_CLIENT_ID = "vaultwarden";
              # Vaultwarden keeps its own session rather than kanidm's tokens, so a kanidm outage doesn't log clients out.
              SSO_AUTH_ONLY_NOT_SESSION = "true";

              # gaia's Stalwart mesh relay (services/stalwart.nix): no auth or
              # STARTTLS offered; hand-synced with gaia.nix relayClients.
              SMTP_HOST = "gaia.nb.lvdar.nl";
              SMTP_PORT = "2525";
              SMTP_SECURITY = "off";
              SMTP_FROM = "vaultwarden@lvdar.nl";
              SMTP_FROM_NAME = "Vaultwarden";
            };
          };

          resources.deployments.vaultwarden.spec.template.spec.priorityClassName = "critical-apps";
        };
      };

      # Nightly sqlite .backup (23:00, before restic at 02:00), so restic copies a consistent DB
      # without stopping the pod; restic backs up backupDir (hosts/endeavour.nix).
      users = lib.mkIf live {
        users.vaultwarden = {
          isSystemUser = true;
          inherit uid;
          group = "vaultwarden";
        };
        groups.vaultwarden.gid = uid;
      };

      systemd = lib.mkIf live {
        services.vaultwarden-backup = {
          description = "sqlite backup of vaultwarden's database";
          serviceConfig = {
            Type = "oneshot";
            User = "vaultwarden";
            Group = "vaultwarden";
            UMask = "0077";
          };
          script = ''
            ${lib.getExe pkgs.sqlite} ${dataDir}/db.sqlite3 ".backup '${backupDir}/db.sqlite3'"
          '';
        };
        timers.vaultwarden-backup = {
          wantedBy = ["timers.target"];
          timerConfig.OnCalendar = "23:00";
        };
      };
    };
  };
}
