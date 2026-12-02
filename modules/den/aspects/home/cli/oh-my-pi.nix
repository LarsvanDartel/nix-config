# home.oh-my-pi — the omp coding agent (https://omp.sh/)
{inputs, ...}: {
  # Any change to omp or its inputs is a ~45 min uncached build: frozen on its own lock, so only
  # `nix run .#write-tack -- omp` moves it, to the newest release tag.
  tack.inputs.omp = {
    url = "github:can1357/oh-my-pi";
    tag = "v{version}";
    frozen = true;
    exclude_follow = ["*"];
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
    };
  in {
    imports = [inputs.omp.homeManagerModules.default];

    programs.omp = {
      enable = true;

      settings = {
        startup.quiet = true;
        modelRoles.default = "anthropic/claude-opus-5-5:high";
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
