# home.oh-my-pi — the omp coding agent (https://omp.sh/)
{inputs, ...}: {
  # Only for the home-manager module; the package is nixpkgs' omp, cached on cache.nixos.org.
  tack.inputs.omp = {
    url = "github:can1357/oh-my-pi";
    tag = "v{version}";
    group = "desktop";
  };

  den.aspects.home.oh-my-pi.homeManager = {
    lib,
    pkgs,
    ...
  }: let
    mcpConfig = (pkgs.formats.json {}).generate "omp-mcp.json" {
      mcpServers.nixos = {
        type = "stdio";
        command = lib.getExe pkgs.mcp-nixos;
      };
      # OAuth, so no token is stored in nix. Home Assistant registers no clients: the ID is the callback's origin.
      mcpServers.home-assistant = {
        type = "http";
        url = "https://hass.lvdar.nl/api/mcp";
        oauth = {
          clientId = "http://localhost:3000";
          redirectUri = "http://localhost:3000/callback";
        };
      };
    };
  in {
    imports = [inputs.omp.homeManagerModules.default];

    programs.omp = {
      enable = true;
      package = lib.mkDefault pkgs.omp;

      settings = {
        startup.quiet = true;
        modelRoles = {
          default = "anthropic/claude-opus-5-6";
          smol = "anthropic/claude-haiku-5-5";
          task = "anthropic/claude-sonnet-5-6";
        };
        # Built-in chart guess; smart mode sends every numeric table to the judge model.
        tui.autoGraph = "always";
        symbolPreset = "nerd";
        composer.shape = "field";
        theme = {
          dark = "titanium";
          light = "light";
        };
        # Prevents a fresh install replaying the setup wizard.
        setupVersion = 2;
      };
    };

    # A copy, not a home.file symlink: `/mcp add` rewrites this file and fails on a read-only store path.
    home.activation.ompMcp = lib.hm.dag.entryAfter ["writeBoundary"] ''
      run install -Dm600 ${mcpConfig} "$HOME/.omp/agent/mcp.json"
    '';

    cosmos.system.impermanence.persist = {
      directories = [".omp"];
    };
  };
}
