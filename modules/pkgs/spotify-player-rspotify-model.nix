# spotify-player — vendored rspotify-model tolerates the episode `language`/`is_externally_hosted` and album `genres` fields Spotify dropped, so search and albums load (aome510/spotify-player#1125).
{...}: {
  nixpkgs.overlays = [
    (_final: prev: {
      spotify-player =
        prev.lib.warnIf (prev.spotify-player.version != "0.25.2") ''
          modules/pkgs/spotify-player-rspotify-model.nix: nixpkgs' spotify-player is now ${prev.spotify-player.version}.
          Check whether it ships an rspotify-model with ramsayleung/rspotify#586; delete the override or bump this guard.
        ''
        (prev.spotify-player.overrideAttrs (old: {
          postPatch =
            (old.postPatch or "")
            + ''
              patch -p1 -d "$cargoDepsCopy/source-registry-0" < ${./_spotify-player/rspotify-model-missing-fields.patch}
            '';
        }));
    })
  ];
}
