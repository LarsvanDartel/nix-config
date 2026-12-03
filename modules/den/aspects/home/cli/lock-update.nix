# home.lock-update — weekly flake.lock bumps of own repos: update, run the checks, then commit and push.
{...}: {
  den.aspects.home.lock-update.homeManager = {
    config,
    lib,
    osConfig,
    pkgs,
    ...
  }: let
    inherit (lib.options) mkOption;
    inherit (lib.types) attrsOf listOf str submodule;

    cfg = config.cosmos.programs.lock-update;

    update = pkgs.writeShellApplication {
      name = "lock-update";
      runtimeInputs = [osConfig.nix.package] ++ (with pkgs; [git openssh coreutils libnotify networkmanager]);
      text = ''
        # A timer that missed its slot fires at login, often before Wi-Fi is up.
        nm-online -q --timeout=300

        work="$(mktemp -d)"
        trap 'rm -rf "$work"' EXIT
        pushed=()
        failed=()

        update() {
          local name="$1" url="$2" dir="$work/$1" check
          shift 2
          echo "== $name"
          if ! git clone --quiet "$url" "$dir"; then failed+=("$name: clone"); return; fi
          if ! (cd "$dir" && nix flake update); then failed+=("$name: nix flake update"); return; fi
          if git -C "$dir" diff --quiet -- flake.lock; then echo "$name: up to date"; return; fi
          for check in "$@"; do
            if ! (cd "$dir" && bash -euo pipefail -c "$check"); then failed+=("$name: $check"); return; fi
          done
          if ! git -C "$dir" commit --quiet -m "chore(deps): update flake.lock" -- flake.lock; then failed+=("$name: commit"); return; fi
          if ! git -C "$dir" push --quiet origin HEAD; then failed+=("$name: push"); return; fi
          pushed+=("$name")
        }

        ${lib.concatStrings (lib.mapAttrsToList (name: repo: ''
            update ${lib.escapeShellArgs ([name repo.url] ++ repo.checks)}
          '')
          cfg.repos)}
        if ((''${#pushed[@]})); then
          notify-send -a lock-update "flake.lock updates pushed" \
            "''${pushed[*]}; pinned ones reach the fleet with nix run .#write-tack -- own"
        fi
        if ((''${#failed[@]})); then
          notify-send -a lock-update -u critical "flake.lock update failed" "$(printf '%s\n' "''${failed[@]}")"
          printf '%s\n' "''${failed[@]}" >&2
          exit 1
        fi
      '';
    };
  in {
    options.cosmos.programs.lock-update.repos = mkOption {
      type = attrsOf (submodule {
        options = {
          url = mkOption {
            type = str;
            description = "Clone and push URL; SSH, so the push uses this host's device key.";
          };
          checks = mkOption {
            type = listOf str;
            default = ["nix flake check"];
            description = "Commands run in the updated clone; the lock is committed only when all pass.";
          };
        };
      });
      default = {};
      description = "Own repositories whose flake.lock is updated weekly.";
    };

    config = lib.mkIf (cfg.repos != {}) {
      home.packages = [update];

      systemd.user.services.lock-update = {
        Unit.Description = "Update and push own repositories' flake.lock";
        Service = {
          Type = "oneshot";
          ExecStart = lib.getExe update;
        };
      };

      systemd.user.timers.lock-update = {
        Unit.Description = "Weekly flake.lock updates of own repositories";
        Timer = {
          OnCalendar = "Mon 06:00";
          Persistent = true;
          RandomizedDelaySec = "1h";
        };
        Install.WantedBy = ["timers.target"];
      };
    };
  };
}
