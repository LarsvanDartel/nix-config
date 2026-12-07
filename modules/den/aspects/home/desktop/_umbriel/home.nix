# home.umbriel — Umbriel's config.toml plus its rotation, gesture and tablet-mode user units.
{cosmosStyling}: {
  config,
  lib,
  osConfig,
  pkgs,
  ...
}: let
  noctalia = cmd: "spawn noctalia msg ${cmd}";
  locked = action: {
    inherit action;
    allow_when_locked = true;
  };
  umbriel = "${osConfig.programs.umbriel.package}/bin/umbriel";
  noctaliaMsg = "${config.programs.noctalia.package}/bin/noctalia msg";
  modes = config.cosmos.desktops.common.styling.modes;

  # Same colour roles as niri's; the config includes the session mode's file (home.theme).
  colorsFor = mode: let
    c = lib.mapAttrs (_: v: "${v}FF") modes.rendered.${mode}.lib.stylix.colors.withHashtag;
    accent = c.${cosmosStyling.accent};
  in
    (pkgs.formats.toml {}).generate "umbriel-colors-${mode}.toml" {
      colors = {
        background = c.base00;
        text_primary = c.base05;
        text_muted = c.base04;
        accent_primary = accent;
        accent_secondary = c.base0A;
        warning = c.base0A;
        error = c.base08;
        border = {
          focused = accent;
          unfocused = c.base02;
          outer = c.base01;
        };
        overview.badge = accent;
        tab_bar = {
          background = c.base01;
          text = c.base04;
          active = accent;
          active_text = c.base00;
          active_unfocused = c.base02;
          active_unfocused_text = c.base05;
          urgent = c.base08;
          urgent_text = c.base00;
        };
      };
    };

  # desktop/tablet.nix's gestures (format and ordering rules there); keep in step by hand. The bottom
  # swipe only opens: touch-down closes the overview, so a toggle on release would reopen it.
  gestures = [
    "1,DU,B,*,R,${umbriel} msg overview-open"
    "1,LR,L,*,R,${umbriel} msg window-focus-left"
    "1,RL,R,*,R,${umbriel} msg window-focus-right"
    "1,UD,T,*,R,${noctaliaMsg} panel-toggle control-center"
    # 34 is SIGRTMIN (glibc), wvkbd's visibility toggle; procps rejects the name.
    "2,DU,B,*,R,${pkgs.procps}/bin/pkill --signal 34 -x wvkbd-mobintl"
    "3,UD,T,*,R,${umbriel} msg window-close"
    "3,DU,*,*,R,${umbriel} msg workspace-next"
    "3,UD,*,*,R,${umbriel} msg workspace-previous"
    "3,RL,*,*,R,${umbriel} msg window-focus-right"
    "3,LR,*,*,R,${umbriel} msg window-focus-left"
    "4,DU,*,*,R,${umbriel} msg overview-open"
    "4,UD,*,*,R,${umbriel} msg overview-close"
  ];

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
        # Umbriel's 90/270 turn counter-clockwise, lisgd's -o clockwise.
        case $transform in
          90) o=3 ;;
          180) o=2 ;;
          270) o=1 ;;
          *) o=0 ;;
        esac
        # -w/-h are the panel's native mode; lisgd scales raw touch coordinates to them.
        lisgd -d /dev/input/touchscreen -o "$o" -w "$width" -h "$height" ${lib.concatMapStringsSep " " (g: "-g ${lib.escapeShellArg g}") gestures} &
        pid=$!
      done < <(${umbriel} subscribe outputs | jq --unbuffered -r '
        [.data[] | select(.name == "eDP-1" and .enabled)
          | "\(.transform) \(.modes[] | select(.current) | "\(.width) \(.height)")"]
        | first // ""')
      [[ -z $pid ]] || kill "$pid"
      exit 1
    '';
  };

  # Applies /run/tablet-mode (desktop/tablet.nix) as niri's switch-events do; keep in step.
  tablet-mode = pkgs.writeShellApplication {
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
        ${noctaliaMsg} "$dock" && exit 0
        sleep 0.5
      done
      exit 1
    '';
  };

  # A bare digit selects a position; named workspaces 1..9 persist and sort first. Keys are keyd's
  # digit-row keysyms (desktop.keyd): Umbriel also matches shifted symbols, which collide across layouts.
  workspaceBinds = lib.listToAttrs (
    lib.flatten (
      lib.imap1 (i: key: [
        {
          name = "Mod+${key}";
          value = "workspace-switch ${toString i}";
        }
        {
          name = "Mod+Shift+${key}";
          value = "column-move-to-workspace ${toString i}";
        }
      ])
      osConfig.cosmos.desktops.input.workspaceKeysyms
    )
  );

  # Validate edits with `umbriel config validate -c <file>`; keys: `umbriel config schema`.
  settings = {
    include.optional.files = ["${modes.current}/umbriel.toml"];

    general = {
      mod_key = "Super";
      show_cheatsheet = false;
    };

    input = {
      keyboard = {
        layout = "us,us";
        variant = "dvp,intl";
        options = "caps:escape,grp:win_space_toggle";
        repeat_delay = 300;
        repeat_rate = 20;
      };
      touchpad = {
        tap = true;
        natural_scroll = true;
        scroll_factor = 0.2;
        accel_profile = "flat";
      };
      touch.map_to_output = "eDP-1";
      tablet.map_to_output = "eDP-1";
    };

    # Integer scales only, as in niri (desktop/_niri/system.nix): the pixel font mangles at 0.8.
    output = {
      "eDP-1" = {
        scale = 1.0;
        position = [0 0];
      };
      "Samsung Electric Company S24F350 H4ZJ601490" = {
        scale = 1.0;
        position = [1920 120];
      };
      "Samsung Electric Company S24R35x H4TN203183" = {
        scale = 1.0;
        position = [0 (-1080)];
      };
    };

    # niri drops the closed panel by itself; Umbriel needs it spelled out.
    events = {
      lid_close = "${umbriel} msg output-disable eDP-1";
      lid_open = "${umbriel} msg output-enable eDP-1";
    };

    # As niri's layout: new columns at half width, Mod+R cycling 1/3, 1/2, 2/3.
    layout = {
      extent_presets = [0.333 0.5 0.667];
      scrolling = {
        default_extent_fraction = 0.5;
        # Columns that don't fill the screen start at the left edge, as in niri.
        center_underfull_strip = false;
      };
      # niri's default-column-display "tabbed": Mod+W is how a column gets split.
      tabs.default_display = "tabbed";
    };

    # Every output gets its own persistent 1..9 (no `output` key).
    workspace = map (i: {name = toString i;}) (lib.range 1 9);

    # As noctalia's Umbriel settings page, except corners and shadows, which follow niri's:
    # square tiles; only floating windows rounded with a shadow (window_rule below).
    appearance = {
      prefer_no_csd = true;
      border_width = 2;
      corner_radius = 0;
      shadow = {
        enabled = false;
        offset_x = 0;
        offset_y = 4;
        softness = 20;
      };
      blur = {
        enabled = true;
        optimized = true;
        passes = 2;
        radius = 3;
        noise = 0.02;
        brightness = 0.9;
        contrast = 0.9;
        saturation = 1.1;
      };
      tab_bar.hide_when_single = true;
    };

    window_rule = [
      {
        blur = true;
        blur_optimized = true;
      }
      {
        match.is_floating = true;
        corner_radius = 6;
        shadow = true;
      }
      {
        match.app_id = "^dev.noctalia.Noctalia$";
        default_floating = true;
        default_floating_size_px = {
          width = 1020;
          height = 900;
        };
      }
      {
        match.app_id = "^dev.noctalia.luciole$";
        default_scrolling_extent = 0.667;
      }
      {
        match.app_id = "^dev.noctalia.luciole-chooser$";
        default_floating = true;
        default_floating_size = {
          width = 0.6;
          height = 0.7;
        };
      }
      {
        match.app_id = "^calculator$";
        default_floating = true;
      }
      # Thunderbird's calendar picker leaves its list blank until resized off its own size.
      (lib.warnIf (osConfig.programs.umbriel.package.version != "0-unstable-2026-11-18") ''
          modules/den/aspects/home/desktop/_umbriel/home.nix: umbriel moved off
          0-unstable-2026-11-18, the version the "Select Calendar" rule was written
          against. Drop the rule, copy an event in Thunderbird and paste it; if the
          calendar list shows without a resize, delete the rule, else bump this guard.
        '' {
          match = {
            app_id = "^thunderbird$";
            title = "^Select Calendar$";
          };
          default_floating = true;
          default_floating_size_px = {
            width = 509;
            height = 240;
          };
        })
    ];

    layer_rule = [
      {
        match.namespace = "^noctalia-(bar-[^\"]+|notification|dock|panel|attached-panel|osd)$";
        blur = true;
        blur_ignore_alpha = 0.6;
        blur_optimized = false;
      }
    ];

    # Same combos as niri's binds (desktop/_niri/system.nix); keep in step by hand. Not ported:
    # Mod+Ctrl+F, Mod+Shift+S, Alt+Print, Mod+P (no Umbriel equivalent).
    keybinds =
      {
        "Mod+Shift+Return" = "spawn foot";
        "Alt+Shift+Return" = "spawn calculator";
        "Mod+Tab" = noctalia "panel-toggle launcher";
        "Mod+B" = noctalia "panel-toggle launcher '/rbw '";
        "Mod+Escape" = noctalia "panel-toggle session";
        "Mod+Shift+Escape" = noctalia "session lock";
        "Mod+V" = noctalia "panel-toggle clipboard";
        # keyd's Mod-tap keysym (desktop.input.modTap.keysym).
        "F19" = noctalia "panel-toggle control-center";
        "Mod+Shift+P" = noctalia "plugin alexander/screen-toolkit:service all colorPicker";
        "Mod+Shift+R" = noctalia "plugin alexander/screen-toolkit:service all qr";
        "Mod+Shift+B" = noctalia "panel-toggle damian-ds7/battery-threshold:panel";
        # niri's Mod+Slash plugin parses niri's config; Umbriel has its own.
        "Mod+Slash" = "cheatsheet-toggle";
        "Mod+Shift+Slash" = "cheatsheet-toggle";

        "Mod+S" = noctalia "screenshot-region";
        "Print" = noctalia "screenshot-region";
        "Ctrl+Print" = noctalia "screenshot-fullscreen";

        "Mod+C" = "screencast-set-window";
        "Mod+Ctrl+C" = "screencast-set-output";
        "Mod+Ctrl+Shift+C" = "screencast-clear";

        "Mod+Shift+C" = "window-close";
        "Mod+T" = "window-toggle-floating";
        "Mod+F" = "window-toggle-fullscreen";
        "Mod+M" = "window-toggle-maximize-to-edges";
        "Mod+Shift+M" = "window-toggle-maximize";

        "Mod+H" = "window-focus-left";
        "Mod+J" = "window-focus-down";
        "Mod+K" = "window-focus-up";
        "Mod+L" = "window-focus-right";
        "Mod+Shift+H" = "column-move-left";
        "Mod+Shift+J" = "window-move-down";
        "Mod+Shift+K" = "window-move-up";
        "Mod+Shift+L" = "column-move-right";
        "Mod+Alt+H" = "output-focus-left";
        "Mod+Alt+J" = "output-focus-down";
        "Mod+Alt+K" = "output-focus-up";
        "Mod+Alt+L" = "output-focus-right";
        "Mod+Alt+Shift+H" = "column-move-to-output-left";
        "Mod+Alt+Shift+J" = "column-move-to-output-down";
        "Mod+Alt+Shift+K" = "column-move-to-output-up";
        "Mod+Alt+Shift+L" = "column-move-to-output-right";
        "Mod+Ctrl+H" = "window-modify-primary-extent -0.1";
        "Mod+Ctrl+L" = "window-modify-primary-extent 0.1";
        "Mod+Ctrl+K" = "window-modify-secondary-extent -0.1";
        "Mod+Ctrl+J" = "window-modify-secondary-extent 0.1";
        "Mod+R" = "window-cycle-primary-extent";

        "Mod+Comma" = "window-consume-or-expel-left";
        "Mod+Period" = "window-consume-or-expel-right";
        "Mod+W" = "column-toggle-tabbed";

        "Mod+O" = "overview-toggle";
        "Alt+Tab" = "overview-toggle";
        "Mod+Page_Down" = "workspace-next";
        "Mod+Page_Up" = "workspace-previous";
        "Mod+Shift+Q" = "session-quit";

        "XF86MonBrightnessUp" = locked "spawn brightnessctl set +5%";
        "XF86MonBrightnessDown" = locked "spawn brightnessctl set 5%-";
        "XF86AudioRaiseVolume" = locked "spawn pamixer -i 5";
        "XF86AudioLowerVolume" = locked "spawn pamixer -d 5";
        "XF86AudioMute" = locked "spawn pamixer --toggle-mute";
        "XF86AudioMicMute" = locked "spawn pamixer --default-source --toggle-mute";
        "XF86AudioNext" = locked "spawn playerctl next";
        "XF86AudioPrev" = locked "spawn playerctl previous";
        "XF86AudioPlay" = locked "spawn playerctl play-pause";
        "XF86AudioStop" = locked "spawn playerctl stop";
      }
      // workspaceBinds;
  };
in {
  # No general.autostart: noctalia's unit starts with graphical-session.target, which umbriel-session.target binds.
  xdg.configFile."umbriel/config.toml".source = (pkgs.formats.toml {}).generate "umbriel-config.toml" settings;

  cosmos.desktops.common.styling.modes = {
    files."umbriel.toml" = colorsFor;
    # The include is watched, but through a link that never changes.
    onSwitch = ''
      ${umbriel} msg config-reload >/dev/null 2>&1 || true
    '';
  };

  systemd.user.services = {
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

    # desktop/tablet.nix's `lisgd` is bound to niri.service, so stays off here.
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
        ExecStart = "${tablet-mode}/bin/tablet-mode";
      };
      Install.WantedBy = ["umbriel-session.target"];
    };
  };

  systemd.user.paths.tablet-mode = {
    Unit = {
      Description = "Watch /run/tablet-mode";
      PartOf = ["umbriel-session.target"];
      After = ["umbriel-session.target"];
    };
    Path.PathChanged = "/run/tablet-mode";
    Install.WantedBy = ["umbriel-session.target"];
  };
}
