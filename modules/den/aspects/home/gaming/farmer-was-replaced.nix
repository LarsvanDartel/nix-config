# home.farmer-was-replaced — points The Farmer Was Replaced's Proton save folder at the git repo in ~/dev/tfwr.
{...}: {
  den.aspects.home.farmer-was-replaced.homeManager = {config, ...}: {
    # The game only sees the repo's saves/ subdir: it lists every directory there as a save slot.
    # See docs/src/notes/home-farmer-was-replaced.md#layout.
    home.file.".local/share/Steam/steamapps/compatdata/2060160/pfx/drive_c/users/steamuser/AppData/LocalLow/TheFarmerWasReplaced/TheFarmerWasReplaced/Saves".source =
      config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dev/tfwr/saves";
  };
}
