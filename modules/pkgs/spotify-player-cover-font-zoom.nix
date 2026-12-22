# spotify-player — re-read the cell pixel size on resize, so the cover image follows a terminal font zoom instead of keeping its startup size.
{...}: {
  nixpkgs.overlays = [
    (_final: prev: {
      spotify-player =
        prev.lib.warnIf (prev.spotify-player.version != "0.25.2") ''
          modules/pkgs/spotify-player-cover-font-zoom.nix: nixpkgs' spotify-player is now ${prev.spotify-player.version}.
          Check whether the cover image still keeps its startup cell size after a font zoom; delete the override or bump this guard.
        ''
        (prev.spotify-player.overrideAttrs (old: {
          postPatch =
            (old.postPatch or "")
            + ''
              patch -p1 < ${./_spotify-player/cover-image-font-zoom.patch}
              patch -p1 -d "$cargoDepsCopy/source-registry-0" < ${./_spotify-player/ratatui-image-set-font-size.patch}
            '';
        }));
    })
  ];
}
