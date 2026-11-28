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

  den.aspects.home.oh-my-pi.homeManager = {...}: {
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

    cosmos.system.impermanence.persist = {
      directories = [".omp"];
    };
  };
}
