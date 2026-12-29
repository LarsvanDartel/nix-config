# home.umbriel — Umbriel's config.toml and its light/dark colour files.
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
  modes = config.cosmos.desktops.common.styling.modes;
  toml = pkgs.formats.toml {};

  # Same colour roles as niri's; the config includes the session mode's file (home.theme).
  colorsFor = mode: let
    c = lib.mapAttrs (_: v: "${v}FF") modes.rendered.${mode}.lib.stylix.colors.withHashtag;
    accent = c.${cosmosStyling.accent};
  in
    toml.generate "umbriel-colors-${mode}.toml" {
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

  # `--index` is a position on the pointer's output; a bare digit is a global name. Keys are keyd's
  # digit-row keysyms (desktop.keyd): Umbriel also matches shifted symbols, which collide across layouts.
  workspaceBinds = lib.listToAttrs (
    lib.flatten (
      lib.imap1 (i: key: [
        {
          name = "Mod+${key}";
          value = "workspace-switch --index ${toString i}";
        }
        {
          name = "Mod+Shift+${key}";
          value = "column-move-to-workspace --index ${toString i}";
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

    input = let
      shared = osConfig.cosmos.desktops.input.shared;
    in {
      keyboard = {
        inherit (shared) layout variant;
        options = shared.xkbOptions;
        repeat_delay = shared.repeatDelay;
        repeat_rate = shared.repeatRate;
      };
      touchpad = {
        tap = true;
        natural_scroll = true;
        scroll_factor = shared.scrollFactor;
        accel_profile = shared.accelProfile;
      };
      touch.map_to_output = "eDP-1";
      tablet.map_to_output = "eDP-1";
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

    # Every output holds a fixed 1..9. No wildcard section exists, so this lists the panel, USB-C/MST
    # and DisplayLink (evdi) connectors; layout stays with shikane, as `workspaces` alone sets no state.
    output = lib.genAttrs (
      ["eDP-1"] ++ lib.concatMap (p: map (i: "${p}-${toString i}") (lib.range 1 8)) ["DP" "DVI-I" "HDMI-A"]
    ) (_: {workspaces = 9;});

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
      (lib.warnIf (osConfig.programs.umbriel.package.version != "1.1.0") ''
          modules/den/aspects/home/desktop/_umbriel/home.nix: umbriel moved off
          1.1.0, the version the "Select Calendar" rule was checked against. Drop
          the rule, copy an event in Thunderbird and paste it; if the calendar list
          shows without a resize, delete the rule, else bump this guard.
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
        "Mod+X" = noctalia "panel-toggle launcher '/r '";
        "Mod+Shift+X" = noctalia ''panel-toggle launcher "/r $(wl-paste -n -t text | head -n1)"'';
        "Mod+Escape" = noctalia "panel-toggle session";
        "Mod+Shift+Escape" = noctalia "session lock";
        "Mod+V" = noctalia "panel-toggle clipboard";
        ${osConfig.cosmos.desktops.input.modTap.keysym} = noctalia "panel-toggle control-center";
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
  options.cosmos.desktops.umbriel.settings = lib.mkOption {
    inherit (toml) type;
    description = "Umbriel's config.toml. Hosts and other aspects add to it.";
  };

  config = {
    cosmos.desktops.umbriel = {inherit settings;};

    # No general.autostart: noctalia's unit starts with graphical-session.target, which umbriel-session.target binds.
    xdg.configFile."umbriel/config.toml".source = toml.generate "umbriel-config.toml" config.cosmos.desktops.umbriel.settings;

    cosmos.desktops.common.styling.modes = {
      files."umbriel.toml" = colorsFor;
      # The include is watched, but through a link that never changes.
      onSwitch = ''
        ${umbriel} msg config-reload >/dev/null 2>&1 || true
      '';
    };
  };
}
