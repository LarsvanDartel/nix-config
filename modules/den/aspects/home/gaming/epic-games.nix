# home.epic-games — Epic's native launcher (Steam runtime FHS, GE-Proton) and its per-user state.
{...}: {
  den.aspects.home.epic-games.homeManager = {pkgs, ...}: {
    home.packages = [pkgs.epic-games-launcher];

    cosmos.system.impermanence.persist.directories = [
      ".config/com.epicgames.eglv2"
      ".local/share/com.epicgames.eglv2"
      # The launcher's default install folder.
      "Games"
    ];
  };
}
