# core.apparmor-review — one-off ntfy reminder with each host's AppArmor complain summary, to reevaluate enforcing.
{den, ...}: {
  den.aspects.core.apparmor-review = {
    includes = [den.aspects.core.notify-failure];

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      notifyCfg = config.cosmos.system.notifyFailure;

      review = pkgs.writeShellApplication {
        name = "apparmor-review";
        runtimeInputs = with pkgs; [curl systemd gnused coreutils];
        text = ''
          summary="$(
            journalctl _TRANSPORT=audit --since -7d --no-pager -o cat --grep 'apparmor="(ALLOWED|DENIED)"' \
              | sed -nE 's/.*apparmor="([A-Z]+)".* profile="([^"/]*)[^"]*".*/\1 \2/p' \
              | sort | uniq -c | sort -rn | head -n 25 || true
          )"

          password="$(cat "$CREDENTIALS_DIRECTORY/ntfy-password")"

          curl -sS --fail --max-time 20 \
            --retry 5 --retry-all-errors --retry-delay 20 --retry-max-time 300 \
            -u "${notifyCfg.user}:$password" \
            -H "Title: ${config.networking.hostName}: AppArmor review due" \
            -H "Priority: default" \
            -H "Tags: shield" \
            -d "Records from the last 7 days (count, verdict, profile):
          ''${summary:-none}

          Recheck the logs (docs/src/apparmor.md#operating) and decide on cosmos.security.apparmor.state = enforce;
          then delete core.apparmor-review." \
            "${notifyCfg.url}/${notifyCfg.topic}"
        '';
      };
    in {
      config = lib.mkIf (config.security.apparmor.enable && notifyCfg.enable) {
        systemd.services.apparmor-review = {
          description = "Post the AppArmor complain-mode summary for review";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe review;
            LoadCredential = "ntfy-password:${config.sops.secrets."keys/ntfy/password".path}";

            DynamicUser = true;
            SupplementaryGroups = ["systemd-journal"];
            CapabilityBoundingSet = [""];
            LockPersonality = true;
            NoNewPrivileges = true;
            PrivateDevices = true;
            PrivateTmp = true;
            ProtectClock = true;
            ProtectControlGroups = true;
            ProtectHome = true;
            ProtectHostname = true;
            ProtectKernelLogs = true;
            ProtectKernelModules = true;
            ProtectKernelTunables = true;
            ProtectSystem = "strict";
            RestrictAddressFamilies = ["AF_INET" "AF_INET6" "AF_UNIX"];
            RestrictNamespaces = true;
            RestrictRealtime = true;
            RestrictSUIDSGID = true;
            SystemCallArchitectures = "native";
            SystemCallFilter = ["@system-service" "~@privileged"];
          };
        };

        systemd.timers.apparmor-review = {
          wantedBy = ["timers.target"];
          timerConfig = {
            OnCalendar =
              lib.warnIf (config.cosmos.security.apparmor.state == "enforce")
              "core.apparmor-review: AppArmor enforces on ${config.networking.hostName}; delete the reminder aspect."
              "2026-12-17 09:00:00";
            Persistent = true;
          };
        };
      };
    };
  };
}
