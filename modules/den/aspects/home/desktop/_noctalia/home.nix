# home.noctalia — noctalia v5 shell settings through home-manager's programs.noctalia.
{
  inputs,
  cosmosStyling,
}: {
  config,
  lib,
  ...
}: let
  fonts = config.cosmos.desktops.common.styling.fonts;
  # Its own role, not stylix's sansSerif, so the shell's face can differ from apps'.
  font = fonts.interface;
  opacity = config.stylix.opacity;
  wallpapers = config.cosmos.desktops.wallpapers;
  modes = config.cosmos.desktops.common.styling.modes;
  plugins = config.cosmos.desktops.noctalia.plugins.enable;
in {
  imports = [(import ./plugins.nix {inherit inputs;})];

  options.cosmos.desktops.noctalia.plugins.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Whether the shell gets its plugins, their widgets and the tools they call.";
  };

  config = {
    # Colours come from stylix's noctalia target, primary aside; the light palette from home.theme.
    programs.noctalia = {
      enable = true;
      systemd.enable = true;
      settings = {
        bar.default = {
          position = "top";
          thickness = 25;
          background_opacity = opacity.desktop;
          radius = 0;
          radius_top_left = 0;
          radius_top_right = 0;
          radius_bottom_left = 0;
          radius_bottom_right = 0;
          concave_edge_corners = false;
          margin_ends = 0;
          margin_edge = 0;
          padding = 10;
          widget_spacing = 16;
          shadow = false;
          start = ["workspaces" "active_window" "media" "privacy"];
          center = ["clock"];
          # Two halves, so host aspects slot widgets in between at the default order (fleet-dns).
          end = lib.mkMerge [
            (lib.mkOrder 900 ([
                "volume"
                "brightness"
                "network"
                "bluetooth"
              ]
              ++ lib.optionals plugins ["phone" "netbird"]))
            (lib.mkOrder 1100 [
              "battery"
              "tray"
              "notifications"
              "control-center"
            ])
          ];
        };

        widget = {
          clock.format = "{:%H:%M %a, %b %d}";
          volume.show_label = true;
          brightness.show_label = true;
          battery = {
            display_mode = "glyph";
            show_label = true;
            label_content = "percent";
          };
          privacy.hide_inactive = true;
          workspaces = {
            # stylix maps tertiary to base0C.
            occupied_color = "tertiary";
            empty_color = "tertiary";
            labels_only_when_occupied = true;
          };
          # The applet keeps running: it is also the pairing agent.
          tray.hidden = ["blueman"];
          phone = lib.mkIf plugins {type = "icefish/phone-connect:bar";};
          netbird = lib.mkIf plugins {type = "lvdar/netbird:status";};
        };

        # Six at most. No DND tile: DND stays on the notifications widget's right-click.
        control_center.shortcuts = map (type: {inherit type;}) ([
            "wifi"
            "bluetooth"
            "power_profile"
            "caffeine"
            "nightlight"
          ]
          ++ lib.optional plugins "icefish/phone-connect:tile");

        shell = {
          font_family = lib.mkForce font.name;
          setup_wizard_enabled = false;
          polkit_agent = true;
          niri_overview_type_to_launch_enabled = true;
          umbriel_overview_type_to_launch_enabled = true;
          launcher = {
            compact = true;
            categories = false;
          };
          panel = {
            transparency_mode = "soft";
            session_placement = "floating";
            session_position = "center";
            open_near_click_control_center = true;
          };
          session = {
            show_shortcuts = true;
            # noctalia has no built-in hibernate or reboot-to-firmware action.
            actions = [
              {
                action = "lock";
                shortcut = "l";
              }
              {
                action = "lock_and_suspend";
                shortcut = "s";
              }
              {
                action = "command";
                label = "Hibernate";
                glyph = "hibernate";
                command = "systemctl hibernate";
                shortcut = "h";
              }
              {
                action = "reboot";
                shortcut = "r";
              }
              {
                action = "logout";
                shortcut = "e";
              }
              {
                action = "shutdown";
                shortcut = "p";
                variant = "destructive";
              }
              {
                action = "command";
                label = "Reboot to UEFI";
                glyph = "cpu";
                command = "systemctl reboot --firmware-setup";
                shortcut = "u";
              }
            ];
          };
          # The persisted dir niri also writes to; the default XDG Pictures is wiped on boot.
          screenshot.directory = "${config.home.homeDirectory}/Pictures/screenshots";
        };

        lockscreen = {
          allow_empty_password = true;
          # The power key's suspend (desktop.power) relies on this to lock first.
          lock_before_suspend = true;
        };

        audio.enable_sounds = false;
        osd.position = "top_right";
        nightlight.enabled = true;
        location = {
          address = "Eindhoven";
          auto_locate = false;
        };

        wallpaper = {
          inherit (wallpapers) directory;
          # Inside `directory`, so the picker shows it selected; stylix's image is a themed store copy.
          default.path = lib.mkForce wallpapers.defaultWallpaper;
        };

        # See docs/src/theming.md#switching.
        hooks.theme_mode_changed = lib.mkIf modes.enable ''${modes.package}/bin/theme sync "$NOCTALIA_THEME_MODE"'';
      };

      customPalettes.stylix = {
        dark.mPrimary = lib.mkForce config.lib.stylix.colors.withHashtag.${cosmosStyling.accent};
        # Menus and the launcher highlight rows with a secondary-container tint; stylix's
        # target would take base0E, a pink.
        dark.mSecondary = lib.mkForce config.lib.stylix.colors.withHashtag.${cosmosStyling.secondaryAccent};
        # The light half; stylix's target writes only the default mode's.
        light = lib.mkIf modes.enable modes.rendered.light.programs.noctalia.customPalettes.stylix.dark;
      };
    };

    cosmos.desktops.common.styling.modes = {
      # One file with both palettes: noctalia switches itself.
      exclude = [".config/noctalia/"];
      onSwitch = ''
        noctalia msg theme-mode-set "$mode" >/dev/null 2>&1 || true
      '';
    };

    systemd.user.services.noctalia.Service = {
      Slice = "session.slice";
      RestartSec = 2;
      # The launcher and plugins open terminals via $TERMINAL (binary only, no -e).
      Environment = ["TERMINAL=${config.cosmos.cli.terminals.defaultStandalone}"];
    };

    cosmos.system.impermanence.persist.directories = [".local/state/noctalia"];

    # settings.toml (GUI/IPC changes) overrides config.toml: reset it every activation so nix
    # stays authoritative, keeping only the mode, which `theme` owns.
    home.activation.noctaliaResetOverrides = lib.hm.dag.entryAfter ["writeBoundary" "theme"] ''
      settings=${lib.escapeShellArg "${config.xdg.stateHome}/noctalia/settings.toml"}
      run rm -f "$settings"
      if mode=$(readlink ${lib.escapeShellArg modes.current}); then
        run mkdir -p "$(dirname "$settings")"
        run printf '[theme]\nmode = "%s"\n' "$mode" >"$settings"
      fi
    '';
  };
}
