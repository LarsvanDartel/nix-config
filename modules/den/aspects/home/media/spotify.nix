# home.spotify — spotify-player, a terminal Spotify client.
{...}: {
  den.aspects.home.spotify.homeManager = {
    pkgs,
    lib,
    ...
  }: let
    inherit (lib.meta) getExe;
  in {
    cosmos.system.impermanence.persist.directories = [".cache/spotify-player"];
    # librespot only creates credentials.json as 0600; older builds left it world-readable.
    systemd.user.tmpfiles.rules = ["z %h/.cache/spotify-player/credentials.json 0600 - - -"];

    programs.spotify-player = {
      enable = true;
      package = pkgs.spotify-player;
      settings = {
        client_id = "04d25548b8384eac9a34d6bef80bd753";
        device.volume = 40;
      };
    };

    xdg.desktopEntries.spotify-player = {
      exec = getExe pkgs.spotify-player;
      name = "Spotify Player";
      terminal = true;
      type = "Application";
      icon = "spotify-client";
      comment = "Terminal Spotify client";
      categories = ["AudioVideo" "Audio" "Music" "Player"];
    };
  };
}
