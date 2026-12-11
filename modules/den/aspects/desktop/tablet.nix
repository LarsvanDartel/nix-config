# desktop.tablet — convertible support: tablet-mode auto-rotation, focus-following wvkbd, lisgd edge gestures, tablet dock.
{...}: {
  den.aspects.desktop.tablet = {
    nixos = {
      lib,
      pkgs,
      ...
    }: {
      # Started and stopped by niri's switch-events (desktop/_niri/system.nix), so it rotates only folded.
      imports = [{systemd.user.services.iio-niri.wantedBy = lib.mkForce [];}];

      hardware.sensor.iio.enable = true;
      services.iio-niri = {
        enable = true;
        extraArgs = ["--monitor" "eDP-1"];
      };

      # Neither compositor exposes the switch state and libinput needs /dev/input, hence root.
      # Read by wvkbd's start and Umbriel's tablet-mode path unit below.
      systemd.services.tablet-mode-switch = {
        description = "Record the tablet-mode switch in /run/tablet-mode";
        wantedBy = ["multi-user.target"];
        # libinput reports a switch already on when it starts, never one that is off.
        script = ''
          echo 0 >/run/tablet-mode
          ${lib.getExe' pkgs.libinput "libinput"} debug-events | while read -r line; do
            case "$line" in
              *"switch tablet-mode state 1"*) echo 1 >/run/tablet-mode ;;
              *"switch tablet-mode state 0"*) echo 0 >/run/tablet-mode ;;
            esac
          done
        '';
        serviceConfig.Restart = "always";
      };

      # lisgd reads the touchscreen itself. uaccess must be tagged before 73-seat-late.rules;
      # extraRules lands in 99-local.rules, too late.
      services.udev.packages = [
        (pkgs.writeTextDir "lib/udev/rules.d/70-touchscreen.rules" ''
          SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_INPUT_TOUCHSCREEN}=="1", TAG+="uaccess", SYMLINK+="input/touchscreen"
        '')
      ];
    };

    provides.to-users.homeManager = {
      config,
      lib,
      osConfig,
      pkgs,
      ...
    }: let
      niri = "${osConfig.programs.niri.package}/bin/niri";
      action = a: "${niri} msg action ${a}";
      umbriel = "${osConfig.programs.umbriel.package}/bin/umbriel";
      umbrielMsg = a: "${umbriel} msg ${a}";
      noctalia = cmd: "${config.programs.noctalia.package}/bin/noctalia msg ${cmd}";

      # nfingers,swipe,edge,distance,actmode,command; edges follow screen orientation (lisgd -o).
      # lisgd runs the first match: an edge-bound gesture must precede the same gesture on `*`.
      gestures = a: [
        "1,DU,B,*,R,${a.overviewEdge}"
        "1,LR,L,*,R,${a.focusLeft}"
        "1,RL,R,*,R,${a.focusRight}"
        "1,UD,T,*,R,${noctalia "panel-toggle control-center"}"
        # 34 is SIGRTMIN (glibc), wvkbd's visibility toggle; procps rejects the name.
        "2,DU,B,*,R,${pkgs.procps}/bin/pkill --signal 34 -x wvkbd-mobintl"
        "3,UD,T,*,R,${a.close}"
        # Content follows the fingers, as with the touchpad's natural scrolling.
        "3,DU,*,*,R,${a.workspaceDown}"
        "3,UD,*,*,R,${a.workspaceUp}"
        "3,RL,*,*,R,${a.focusRight}"
        "3,LR,*,*,R,${a.focusLeft}"
        "4,DU,*,*,R,${a.overviewOpen}"
        "4,UD,*,*,R,${a.overviewClose}"
      ];
      gestureArgs = a: lib.concatMapStringsSep " " (g: "-g ${lib.escapeShellArg g}") (gestures a);

      niriGestures = gestureArgs {
        overviewEdge = action "toggle-overview";
        focusLeft = action "focus-column-left";
        focusRight = action "focus-column-right";
        close = action "close-window";
        workspaceDown = action "focus-workspace-down";
        workspaceUp = action "focus-workspace-up";
        overviewOpen = action "open-overview";
        overviewClose = action "close-overview";
      };

      umbrielGestures = gestureArgs {
        # Only opens: touch-down closes Umbriel's overview, so a toggle on release would reopen it.
        overviewEdge = umbrielMsg "overview-open";
        focusLeft = umbrielMsg "window-focus-left";
        focusRight = umbrielMsg "window-focus-right";
        close = umbrielMsg "window-close";
        workspaceDown = umbrielMsg "workspace-next";
        workspaceUp = umbrielMsg "workspace-previous";
        overviewOpen = umbrielMsg "overview-open";
        overviewClose = umbrielMsg "overview-close";
      };

      # lisgd -o turns clockwise; both compositors' 90/270 turn counter-clockwise.
      lisgdOrientation = ''
        case $transform in
          90) o=3 ;;
          180) o=2 ;;
          270) o=1 ;;
          *) o=0 ;;
        esac
      '';

      wvkbd = pkgs.wvkbd.overrideAttrs (old: {
        patches = (old.patches or []) ++ [./_wvkbd-dvorak-hide.patch ./_wvkbd-im-follow.patch];
      });

      # Shows on a focused text field only while folded; the switch hooks send 35 (resume) and 36 (pause, hide).
      # A signal that lands before wvkbd listens kills it, and the restart reads the state here.
      wvkbd-tablet = pkgs.writeShellScript "wvkbd-tablet" ''
        follow=--auto-paused
        [[ $(cat /run/tablet-mode 2>/dev/null) == 1 ]] && follow=--auto
        # Heights in px at scale 1 (desktop/_niri/system.nix): about a quarter of the panel either way round.
        exec ${wvkbd}/bin/wvkbd-mobintl --hidden "$follow" -L 280 -H 450
      '';

      lisgd-niri = pkgs.writeShellApplication {
        name = "lisgd-niri";
        runtimeInputs = [pkgs.lisgd pkgs.jq pkgs.iio-sensor-proxy];
        text = ''
          # lisgd reads the output transform only at startup, so restart it on rotation.
          state() {
            ${niri} msg -j outputs | jq -r '.["eDP-1"] | select(.logical) |
              "\(.logical.transform) \(.modes[.current_mode].width) \(.modes[.current_mode].height)"'
          }

          pid=""
          start() {
            if [[ -n $pid ]]; then
              kill "$pid" 2>/dev/null || true
              wait "$pid" 2>/dev/null || true
              pid=""
            fi
            [[ -n $1 ]] || return 0
            read -r transform width height <<<"$1"
            ${lisgdOrientation}
            # -w/-h are the panel's native mode; lisgd scales raw touch coordinates to them.
            lisgd -d /dev/input/touchscreen -o "$o" -w "$width" -h "$height" ${niriGestures} &
            pid=$!
          }

          current=$(state)
          start "$current"

          while read -r line; do
            [[ $line == *"orientation changed"* ]] || continue
            # iio-niri applies the transform on the same signal; wait for it to land.
            for _ in 1 2 3 4 5 6 7 8 9 10; do
              sleep 0.2
              new=$(state)
              [[ $new != "$current" ]] && break
            done
            if [[ $new != "$current" ]]; then
              current=$new
              start "$current"
            fi
          done < <(monitor-sensor --accel)
          [[ -z $pid ]] || wait "$pid"
        '';
      };

      lisgd-umbriel = pkgs.writeShellApplication {
        name = "lisgd-umbriel";
        runtimeInputs = [pkgs.lisgd pkgs.jq];
        text = ''
          # lisgd reads the output transform only at startup, so restart it whenever
          # eDP-1's transform or mode changes ("" while it is off).
          pid=""
          current="none"
          while read -r state; do
            [[ $state != "$current" ]] || continue
            current=$state
            if [[ -n $pid ]]; then
              kill "$pid" 2>/dev/null || true
              wait "$pid" 2>/dev/null || true
              pid=""
            fi
            [[ -n $state ]] || continue
            read -r transform width height <<<"$state"
            ${lisgdOrientation}
            # -w/-h are the panel's native mode; lisgd scales raw touch coordinates to them.
            lisgd -d /dev/input/touchscreen -o "$o" -w "$width" -h "$height" ${umbrielGestures} &
            pid=$!
          done < <(${umbriel} subscribe outputs | jq --unbuffered -r '
            [.data[] | select(.name == "eDP-1" and .enabled)
              | "\(.transform) \(.modes[] | select(.current) | "\(.width) \(.height)")"]
            | first // ""')
          [[ -z $pid ]] || kill "$pid"
          exit 1
        '';
      };

      # Applies /run/tablet-mode in Umbriel as niri's switch-events do (desktop/_niri/system.nix); keep in step.
      umbriel-tablet-mode = pkgs.writeShellApplication {
        name = "tablet-mode";
        runtimeInputs = [pkgs.procps pkgs.systemd pkgs.wlr-randr];
        text = ''
          # 35 resumes wvkbd's focus-following, 36 pauses and hides it (desktop/_wvkbd-im-follow.patch).
          if [[ $(cat /run/tablet-mode 2>/dev/null) == 1 ]]; then
            signal=35 dock=dock-show
            systemctl --user start umbriel-autorotate.service
          else
            signal=36 dock=dock-hide
            systemctl --user stop umbriel-autorotate.service
            # Fails while the lid has eDP-1 off.
            wlr-randr --output eDP-1 --transform normal || true
          fi
          pkill --signal "$signal" -x wvkbd-mobintl || true
          # A session started folded runs this before noctalia listens.
          for _ in $(seq 20); do
            ${noctalia "\"$dock\""} && exit 0
            sleep 0.5
          done
          exit 1
        '';
      };
    in {
      systemd.user.services = lib.mkMerge [
        {
          wvkbd = {
            Unit = {
              Description = "wvkbd on-screen keyboard (follows text focus in tablet mode)";
              PartOf = ["graphical-session.target"];
              After = ["graphical-session.target"];
            };
            Service = {
              ExecStart = "${wvkbd-tablet}";
              Restart = "on-failure";
            };
            Install.WantedBy = ["graphical-session.target"];
          };

          # The gestures are niri actions, so this runs only in niri sessions.
          lisgd = {
            Unit = {
              Description = "lisgd touchscreen edge-swipe gestures for niri";
              PartOf = ["niri.service"];
              After = ["niri.service"];
              ConditionPathExists = "/dev/input/touchscreen";
            };
            Service = {
              ExecStart = "${lisgd-niri}/bin/lisgd-niri";
              Restart = "on-failure";
            };
            Install.WantedBy = ["niri.service"];
          };
        }

        (lib.mkIf (osConfig.programs.umbriel.enable or false) {
          # Started and stopped by tablet-mode below, so it rotates only folded.
          umbriel-autorotate = {
            Unit = {
              Description = "Rotate eDP-1 from the accelerometer (Umbriel has no iio tool)";
              PartOf = ["umbriel-session.target"];
              After = ["umbriel-session.target"];
            };
            Service = {
              ExecStart = toString (pkgs.writeShellScript "umbriel-autorotate" ''
                # Same orientation→transform mapping as iio-niri.
                ${pkgs.iio-sensor-proxy}/bin/monitor-sensor --accel | while read -r line; do
                  case "$line" in
                    *"orientation: normal"*|*"orientation changed: normal"*) t=normal ;;
                    *"orientation: left-up"*|*"orientation changed: left-up"*) t=90 ;;
                    *"orientation: bottom-up"*|*"orientation changed: bottom-up"*) t=180 ;;
                    *"orientation: right-up"*|*"orientation changed: right-up"*) t=270 ;;
                    *) continue ;;
                  esac
                  ${pkgs.wlr-randr}/bin/wlr-randr --output eDP-1 --transform "$t"
                done
              '');
              Restart = "on-failure";
            };
          };

          lisgd-umbriel = {
            Unit = {
              Description = "lisgd touchscreen gestures for Umbriel";
              PartOf = ["umbriel-session.target"];
              After = ["umbriel-session.target"];
              ConditionPathExists = "/dev/input/touchscreen";
            };
            Service = {
              ExecStart = "${lisgd-umbriel}/bin/lisgd-umbriel";
              Restart = "on-failure";
            };
            Install.WantedBy = ["umbriel-session.target"];
          };

          # Also run at login, for a session started folded.
          tablet-mode = {
            Unit = {
              Description = "Apply /run/tablet-mode: wvkbd focus-following, the noctalia dock, auto-rotation";
              PartOf = ["umbriel-session.target"];
              After = ["umbriel-session.target" "noctalia.service" "wvkbd.service"];
            };
            Service = {
              Type = "oneshot";
              ExecStart = "${umbriel-tablet-mode}/bin/tablet-mode";
            };
            Install.WantedBy = ["umbriel-session.target"];
          };
        })
      ];

      systemd.user.paths.tablet-mode = lib.mkIf (osConfig.programs.umbriel.enable or false) {
        Unit = {
          Description = "Watch /run/tablet-mode";
          PartOf = ["umbriel-session.target"];
          After = ["umbriel-session.target"];
        };
        Path.PathChanged = "/run/tablet-mode";
        Install.WantedBy = ["umbriel-session.target"];
      };

      # Off until tablet mode runs `noctalia msg dock-show`: niri's switch-events, Umbriel's tablet-mode unit.
      programs.noctalia.settings.dock = {
        launcher_position = "start";
        pinned = ["zen-twilight" "foot" "thunderbird"];
        magnification = false;
      };
    };
  };
}
