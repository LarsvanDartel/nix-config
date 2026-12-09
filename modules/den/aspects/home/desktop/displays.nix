# home.displays — compositor-agnostic display layouts: shikane applies profiles, display-layouts manages them.
{...}: {
  den.aspects.home.displays.homeManager = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.cosmos.desktops.displays;

    # shikane re-enables a closed laptop panel when it applies a profile on hotplug.
    lid-guard = pkgs.writeShellApplication {
      name = "shikane-lid-guard";
      runtimeInputs = [pkgs.wlr-randr pkgs.jq];
      text = ''
        grep -qs closed /proc/acpi/button/lid/*/state || exit 0
        wlr-randr --json | jq -r '
          if any(.[]; .enabled and (.name | startswith("eDP") | not))
          then .[] | select(.enabled and (.name | startswith("eDP"))) | .name
          else empty end' |
          while read -r output; do wlr-randr --output "$output" --off; done
      '';
    };

    repo = pkgs.writeText "shikane-profiles.json" (builtins.toJSON cfg.profiles);

    display-layouts =
      pkgs.writers.writePython3Bin "display-layouts" {
        libraries = [pkgs.python3Packages.tomli-w];
        flakeIgnore = ["E501"];
      } (builtins.replaceStrings ["@shikanectl@" "@notifySend@" "@systemctl@" "@lidGuard@" "@repo@"] [
        (lib.getExe' pkgs.shikane "shikanectl")
        (lib.getExe' pkgs.libnotify "notify-send")
        (lib.getExe' pkgs.systemd "systemctl")
        (lib.getExe lid-guard)
        "${repo}"
      ] (builtins.readFile ./_displays/display-layouts.py));
  in {
    options.cosmos.desktops.displays.profiles = lib.mkOption {
      type = lib.types.listOf (pkgs.formats.json {}).type;
      default = [];
      description = ''
        shikane profiles (shikane(5) `[[profile]]` tables) kept in the repo. Layouts saved with
        `display-layouts save` take priority over these when both match the same displays.
      '';
    };

    config = {
      home.packages = [pkgs.wdisplays display-layouts];

      xdg.desktopEntries.display-layouts = {
        name = "Manage display layouts";
        exec = "display-layouts";
        icon = "video-display";
        terminal = false;
      };

      systemd.user.services.shikane = {
        Unit = {
          Description = "Apply display layouts from shikane profiles";
          PartOf = ["graphical-session.target"];
          After = ["graphical-session.target"];
        };
        Service = {
          ExecStartPre = "${lib.getExe display-layouts} assemble";
          ExecStart = "${lib.getExe' pkgs.shikane "shikane"} -c %t/shikane/config.toml";
          ExecReload = [
            "${lib.getExe display-layouts} assemble"
            "${lib.getExe' pkgs.shikane "shikanectl"} reload"
          ];
          Restart = "on-failure";
        };
        Install.WantedBy = ["graphical-session.target"];
      };

      cosmos.system.impermanence.persist.directories = [".local/state/shikane"];
    };
  };
}
