# spotify-player — a reconnect after Spotify closes the session keeps the current volume instead of resetting to the configured device volume.
{...}: {
  nixpkgs.overlays = [
    (_final: prev: {
      spotify-player =
        prev.lib.warnIf (prev.spotify-player.version != "0.25.2") ''
          modules/pkgs/spotify-player-reconnect-volume.nix: nixpkgs' spotify-player is now ${prev.spotify-player.version}.
          Check whether a session reconnect still resets the volume to `device.volume`; delete the override or bump this guard.
        ''
        (prev.spotify-player.overrideAttrs (old: {
          postPatch =
            (old.postPatch or "")
            + ''
              patch -p1 < ${./_spotify-player/reconnect-keep-volume.patch}
            '';
        }));
    })
  ];
}
