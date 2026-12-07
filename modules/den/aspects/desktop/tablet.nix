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
      # Read by wvkbd's start below and by Umbriel's tablet-mode.path (home/desktop/_umbriel/home.nix).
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
      noctalia = cmd: "${config.programs.noctalia.package}/bin/noctalia msg ${cmd}";

      # nfingers,swipe,edge,distance,actmode,command; edges follow screen orientation (lisgd -o).
      # lisgd runs the first match: an edge-bound gesture must precede the same gesture on `*`.
      gestures = [
        "1,DU,B,*,R,${action "toggle-overview"}"
        "1,LR,L,*,R,${action "focus-column-left"}"
        "1,RL,R,*,R,${action "focus-column-right"}"
        "1,UD,T,*,R,${noctalia "panel-toggle control-center"}"
        # 34 is SIGRTMIN (glibc), wvkbd's visibility toggle; procps rejects the name.
        "2,DU,B,*,R,${pkgs.procps}/bin/pkill --signal 34 -x wvkbd-mobintl"
        "3,UD,T,*,R,${action "close-window"}"
        # Content follows the fingers, as with the touchpad's natural scrolling.
        "3,DU,*,*,R,${action "focus-workspace-down"}"
        "3,UD,*,*,R,${action "focus-workspace-up"}"
        "3,RL,*,*,R,${action "focus-column-right"}"
        "3,LR,*,*,R,${action "focus-column-left"}"
        "4,DU,*,*,R,${action "open-overview"}"
        "4,UD,*,*,R,${action "close-overview"}"
      ];
      gestureArgs = lib.concatMapStringsSep " " (g: "-g ${lib.escapeShellArg g}") gestures;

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
            # niri's 90/270 turn counter-clockwise, lisgd's -o clockwise.
            case $transform in
              90) o=3 ;;
              180) o=2 ;;
              270) o=1 ;;
              *) o=0 ;;
            esac
            # -w/-h are the panel's native mode; lisgd scales raw touch coordinates to them.
            lisgd -d /dev/input/touchscreen -o "$o" -w "$width" -h "$height" ${gestureArgs} &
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
    in {
      systemd.user.services = {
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
      };

      # Off until tablet mode runs `noctalia msg dock-show`: niri's switch-events,
      # Umbriel's tablet-mode unit (home/desktop/_umbriel/home.nix).
      programs.noctalia.settings.dock = {
        launcher_position = "start";
        pinned = ["zen-twilight" "foot" "thunderbird"];
        magnification = false;
      };
    };
  };
}
