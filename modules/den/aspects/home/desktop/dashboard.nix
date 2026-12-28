# home.dashboard — a web page as Umbriel's screensaver: fullscreen on the last workspace, shown when idle, screen off at night and in sleep mode.
{...}: {
  den.aspects.home.dashboard.homeManager = {
    config,
    lib,
    osConfig,
    pkgs,
    ...
  }: let
    cfg = config.cosmos.desktops.dashboard;
    workspace = 9;

    screensaver = pkgs.writeShellApplication {
      name = "screensaver";
      runtimeInputs = [osConfig.programs.umbriel.package pkgs.coreutils];
      text = ''
        idle=$XDG_RUNTIME_DIR/screensaver-idle
        sleep=$XDG_RUNTIME_DIR/screensaver-sleep

        power() {
          local now
          now=$(date +%H:%M)
          if [[ -e $sleep || $now < "${cfg.night.end}" || ! $now < "${cfg.night.start}" ]]; then
            umbriel msg dpms-off
          else
            umbriel msg dpms-on
          fi
        }

        case $1 in
          idle)
            touch "$idle"
            umbriel msg workspace-switch --index ${toString workspace}
            umbriel msg cursor-hide
            power
            ;;
          resume)
            rm -f "$idle"
            umbriel msg dpms-on
            umbriel msg workspace-focus-last
            ;;
          # At the edges of the night, for a screen that is already idle.
          tick) [[ ! -e $idle ]] || power ;;
          sleep-on)
            touch "$sleep"
            [[ ! -e $idle ]] || power
            ;;
          sleep-off)
            rm -f "$sleep"
            [[ ! -e $idle ]] || power
            ;;
        esac
      '';
    };

    # Answers one HTTP request on its socket: `POST /on` or `POST /off`, sleep mode's state.
    sleepRequest = pkgs.writeShellApplication {
      name = "screensaver-sleep-request";
      text = ''
        method="" path=""
        read -r -t 5 method path _ || true
        # Unread headers would reset the connection before the answer arrives.
        while read -r -t 5 header && [[ -n ''${header%$'\r'} ]]; do :; done

        status="204 No Content"
        case "$method $path" in
          "POST /on") ${lib.getExe screensaver} sleep-on >&2 || status="500 Internal Server Error" ;;
          "POST /off") ${lib.getExe screensaver} sleep-off >&2 || status="500 Internal Server Error" ;;
          *) status="404 Not Found" ;;
        esac
        printf 'HTTP/1.1 %s\r\nContent-Length: 0\r\nConnection: close\r\n\r\n' "$status"
      '';
    };
  in {
    options.cosmos.desktops.dashboard = {
      url = lib.mkOption {
        type = lib.types.str;
        description = "Page shown as the screensaver, in a Chromium profile of its own.";
      };
      timeout = lib.mkOption {
        type = lib.types.ints.positive;
        default = 180;
        description = "Seconds without input before the page is shown.";
      };
      sleepPort = lib.mkOption {
        type = lib.types.nullOr lib.types.port;
        default = null;
        description = "TCP port on which Home Assistant reports sleep mode; the host opens it to that machine only.";
      };
      night = {
        start = lib.mkOption {
          type = lib.types.str;
          default = "23:30";
          description = "From this time (HH:MM, before midnight) an idle screen is switched off.";
        };
        end = lib.mkOption {
          type = lib.types.str;
          default = "07:00";
          description = "From this time (HH:MM) an idle screen shows the page again.";
        };
      };
    };

    config = {
      cosmos.system.impermanence.persist.directories = [".config/dashboard"];

      # Chromium names an app window after its URL; nothing else here opens one.
      cosmos.desktops.umbriel.settings.window_rule = [
        {
          match.app_id = "^chrome-";
          default_workspace = workspace;
          default_fullscreen = true;
          default_focused = false;
        }
      ];

      services.swayidle = {
        enable = true;
        timeouts = [
          {
            inherit (cfg) timeout;
            command = "${lib.getExe screensaver} idle";
            resumeCommand = "${lib.getExe screensaver} resume";
          }
        ];
      };

      systemd.user = {
        services = {
          dashboard = {
            Unit = {
              Description = "Dashboard browser";
              PartOf = ["graphical-session.target"];
              After = ["graphical-session.target"];
            };
            Service = {
              ExecStart = lib.escapeShellArgs [
                (lib.getExe pkgs.chromium)
                "--app=${cfg.url}"
                "--user-data-dir=${config.xdg.configHome}/dashboard"
                "--ozone-platform=wayland"
                # The keyring stays locked: nobody types a password at login.
                "--password-store=basic"
                "--no-first-run"
                "--hide-crash-restore-bubble"
              ];
              Restart = "always";
              RestartSec = 5;
            };
            Install.WantedBy = ["graphical-session.target"];
          };

          screensaver-tick = {
            Unit.Description = "Switch an idle screen off for the night, or on again";
            Service = {
              Type = "oneshot";
              ExecStart = "${lib.getExe screensaver} tick";
            };
          };

          "screensaver-sleep@" = lib.mkIf (cfg.sleepPort != null) {
            Unit.Description = "Take sleep mode's state from Home Assistant";
            Service = {
              ExecStart = lib.getExe sleepRequest;
              StandardInput = "socket";
              StandardError = "journal";
              TimeoutStartSec = 20;
              RuntimeMaxSec = 20;
            };
          };
        };

        sockets.screensaver-sleep = lib.mkIf (cfg.sleepPort != null) {
          Unit.Description = "Sleep mode's state from Home Assistant";
          Socket = {
            ListenStream = cfg.sleepPort;
            Accept = true;
            MaxConnections = 4;
          };
          Install.WantedBy = ["sockets.target"];
        };

        timers.screensaver-tick = {
          Unit.Description = "Edges of the night for an idle screen";
          Timer.OnCalendar = [cfg.night.start cfg.night.end];
          Install.WantedBy = ["timers.target"];
        };
      };
    };
  };
}
