# spotify-player — librespot from PR #1870 so `uris` plays (liked tracks, search, single tracks) work on the integrated device (aome510/spotify-player#1120).
{...}: {
  nixpkgs.overlays = [
    (final: prev: {
      spotify-player =
        prev.lib.warnIf (prev.spotify-player.version != "0.25.2") ''
          modules/pkgs/spotify-player-webapi-play.nix: nixpkgs' spotify-player is now ${prev.spotify-player.version}.
          Check whether it ships librespot with spotify:webapi context support (aome510/spotify-player#1120); delete the override or bump this guard.
        ''
        (prev.spotify-player.overrideAttrs (old: let
          patches =
            (old.patches or [])
            ++ [
              (final.fetchpatch {
                url = "https://github.com/meisbokai/spotify-player/commit/23015aca505738012c806cf82fb0fc344105f4ea.patch";
                hash = "sha256-5DdKRKvp/5DRCfzJEothpfYFrysRhfCJi3Gn+HFLCSE=";
              })
            ];
        in {
          inherit patches;
          cargoDeps = final.rustPlatform.fetchCargoVendor {
            inherit (old) src;
            inherit patches;
            name = "${old.pname}-${old.version}";
            hash = "sha256-cLoFc541tnH+4/sxTMPMqt8tm3S5kKMxtP+I5h4qJAM=";
          };
        }));
    })
  ];
}
