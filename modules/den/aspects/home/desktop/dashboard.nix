# home.dashboard — a web page as Umbriel's screensaver: fullscreen on the last workspace, shown at login and when idle, screen off in sleep mode.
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
      runtimeInputs = [osConfig.programs.umbriel.package osConfig.systemd.package pkgs.coreutils pkgs.jq];
      text = ''
        idle=$XDG_RUNTIME_DIR/screensaver-idle
        sleep=$XDG_RUNTIME_DIR/screensaver-sleep

        power() {
          if [[ -e $sleep ]]; then
            umbriel msg dpms-off
          else
            umbriel msg dpms-on
          fi
        }

        # Through swayidle, so that input brings the desktop back.
        idle-now() { systemctl --user kill --kill-whom=main --signal=USR1 swayidle.service; }

        case $1 in
          idle)
            touch "$idle"
            umbriel msg workspace-switch --index ${toString workspace}
            # The window opens unfocused, and the bar stays above a fullscreen window until it has focus.
            window=$(umbriel windows --json | jq -r 'map(select(.app_id | startswith("chrome-"))) | .[0].id // empty')
            [[ -z $window ]] || umbriel msg window-focus "$window"
            umbriel msg cursor-hide
            power
            ;;
          resume)
            rm -f "$idle"
            umbriel msg dpms-on
            umbriel msg workspace-focus-last
            ;;
          sleep-on)
            # Home Assistant repeats the state when the player reconnects.
            [[ ! -e $sleep ]] || exit 0
            touch "$sleep"
            if [[ -e $idle ]]; then power; else idle-now; fi
            ;;
          sleep-off)
            rm -f "$sleep"
            [[ ! -e $idle ]] || power
            ;;
          # At login, once the page has its window.
          start)
            for _ in {1..60}; do
              if [[ $(umbriel windows) == *chrome-* ]]; then
                idle-now
                exit 0
              fi
              sleep 1
            done
            exit 1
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

          screensaver-start = {
            Unit = {
              Description = "Show the dashboard at login";
              PartOf = ["graphical-session.target"];
              After = ["graphical-session.target" "swayidle.service" "dashboard.service"];
            };
            Service = {
              Type = "oneshot";
              # Else every switch would start it again.
              RemainAfterExit = true;
              ExecStart = "${lib.getExe screensaver} start";
            };
            Install.WantedBy = ["graphical-session.target"];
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
      };
    };
  };
}
