# desktop.input-focus — input from the laptop's own keyboard or touchpad focuses eDP-1, from external devices the external output.
{den, ...}: {
  den.aspects.desktop.input-focus = {
    includes = [den.aspects.desktop.keyd];

    nixos = {pkgs, ...}: {
      # keyd grabs every keyboard, so only keyd knows which one was typed on (_keyd-device-activity.patch).
      services.keyd.package = pkgs.keyd.overrideAttrs (old: {
        patches = (old.patches or []) ++ [./_keyd-device-activity.patch];
      });
      # keyd makes its socket 0660 under its own group; `keyd listen` needs it as the user.
      systemd.services.keyd.serviceConfig.Group = "keyd";
      users.groups.keyd = {};
      cosmos.user.extraGroups = ["keyd"];
    };

    provides.to-users.homeManager = {
      lib,
      osConfig,
      pkgs,
      ...
    }: let
      # `backend` defines focused, enabled (one output per line) and focus <output>.
      input-focus = name: backend:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = [osConfig.services.keyd.package pkgs.jq pkgs.systemd];
          text = ''
            panel=eDP-1
            ${backend}

            has() {
              local o
              for o in "''${outputs[@]}"; do [[ $o != "$1" ]] || return 0; done
              return 1
            }

            # Keyboards and pointers switch sides separately, so the laptop keyboard with an external mouse never flips focus.
            declare -A class side
            external=""
            while read -r tag path; do
              [[ $tag == @* ]] || continue
              key="$tag $path"
              if [[ -z ''${class[$key]+set} ]]; then
                props=$(udevadm info --query=property --name="$path" 2>/dev/null) || continue
                kind=-
                if [[ $props =~ (^|$'\n')ID_INPUT_KEYBOARD=1 ]]; then
                  kind=keyboard
                elif [[ $props =~ (^|$'\n')ID_INPUT_(MOUSE|TOUCHPAD|TOUCHSCREEN|TABLET)=1 ]]; then
                  kind=pointer
                fi
                where=internal
                [[ ! $props =~ (^|$'\n')ID_BUS=(usb|bluetooth)($'\n'|$) ]] || where=external
                class[$key]="$kind $where"
              fi
              read -r kind where <<<"''${class[$key]}"
              [[ $kind != - && ''${side[$kind]:-} != "$where" ]] || continue
              side[$kind]=$where

              mapfile -t outputs < <(enabled)
              current=$(focused)
              if [[ $where == internal ]]; then
                if has "$panel" && [[ $current != "$panel" ]]; then
                  external=$current
                  focus "$panel"
                fi
              elif [[ $current == "$panel" ]]; then
                if [[ -z $external ]] || ! has "$external"; then
                  external=""
                  for o in "''${outputs[@]}"; do
                    if [[ $o != "$panel" ]]; then
                      external=$o
                      break
                    fi
                  done
                fi
                if [[ -n $external ]]; then focus "$external"; fi
              fi
            done < <(keyd listen)
            exit 1
          '';
        };

      niri = "${osConfig.programs.niri.package}/bin/niri";
      umbriel = "${osConfig.programs.umbriel.package}/bin/umbriel";

      unit = name: backend: target: {
        Unit = {
          Description = "Focus the output on the side (laptop or external) of the input device in use";
          PartOf = [target];
          After = [target];
        };
        Service = {
          ExecStart = lib.getExe (input-focus name backend);
          # `keyd listen` ends whenever keyd restarts.
          Restart = "always";
          RestartSec = 5;
        };
        Install.WantedBy = [target];
      };
    in {
      systemd.user.services =
        lib.optionalAttrs osConfig.programs.niri.enable {
          input-focus-niri = unit "input-focus-niri" ''
            focused() { ${niri} msg -j focused-output | jq -r '.name // ""'; }
            enabled() { ${niri} msg -j outputs | jq -r 'to_entries[] | select(.value.logical != null) | .key'; }
            focus() { ${niri} msg action focus-monitor "$1"; }
          '' "niri.service";
        }
        // lib.optionalAttrs (osConfig.programs.umbriel.enable or false) {
          input-focus-umbriel = unit "input-focus-umbriel" ''
            focused() { ${umbriel} outputs --json | jq -r '.[] | select(.focused) | .name'; }
            enabled() { ${umbriel} outputs --json | jq -r '.[] | select(.enabled) | .name'; }
            # Umbriel focuses outputs only by direction or cycle.
            focus() {
              local _
              for _ in "''${outputs[@]}"; do
                [[ $(focused) != "$1" ]] || return 0
                ${umbriel} msg output-focus-next >/dev/null
              done
            }
          '' "umbriel-session.target";
        };
    };
  };
}
