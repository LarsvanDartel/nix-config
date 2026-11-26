# home.luciole — the Luciole file manager, coloured by noctalia's built-in template.
{...}: {
  den.aspects.home.luciole.homeManager = {
    config,
    inputs,
    lib,
    ...
  }: let
    cfg = config.cosmos.programs.luciole;
  in {
    imports = [inputs.luciole.homeModules.default];

    options.cosmos.programs.luciole.defaultApplication = lib.mkOption {
      type = lib.types.bool;
      default = false;
    };

    config = {
      programs.luciole = {
        enable = true;
        settings = {
          # A schema bump then fails the build-time `config validate` instead of loading half a file.
          schema_version = 1;
          browser = {
            view_mode = "miller";
            show_hidden = true;
            chooser_show_hidden = true;
            restore_last_window = true;
            remember_folder_views = true;
            background_opacity = config.stylix.opacity.applications;
            # D-Bus-activated instances (portal, FileManager1) get no $TERMINAL.
            terminal_command = config.cosmos.cli.terminals.defaultStandalone;
          };
        };
      };

      # Writes ~/.config/luciole/colors.toml in the session's mode; Luciole reloads it live.
      programs.noctalia.settings.theme.templates = lib.mkIf config.programs.noctalia.enable {
        enable_builtin_templates = true;
        builtin_ids = ["luciole"];
      };

      xdg.mimeApps = lib.mkIf cfg.defaultApplication {
        enable = true;
        defaultApplications."inode/directory" = ["dev.noctalia.luciole.desktop"];
      };

      cosmos.system.impermanence.persist.directories = [".local/state/luciole"];
    };
  };
}
