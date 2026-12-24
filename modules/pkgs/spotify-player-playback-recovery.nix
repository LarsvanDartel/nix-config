# spotify-player — PR #1089: after a session reconnect, ignore the dead device's leftover playback and connect the new integrated device (aome510/spotify-player#1089).
{...}: {
  nixpkgs.overlays = [
    (final: prev: {
      spotify-player =
        prev.lib.warnIf (prev.spotify-player.version != "0.25.2") ''
          modules/pkgs/spotify-player-playback-recovery.nix: nixpkgs' spotify-player is now ${prev.spotify-player.version}.
          Check whether it includes aome510/spotify-player#1089; delete the override or bump this guard.
        ''
        (prev.spotify-player.overrideAttrs (old: {
          patches =
            (old.patches or [])
            ++ [
              (final.fetchpatch {
                url = "https://github.com/3-rt/spotify-player/commit/bb9f3ec7e597ef3e8ffc2c8876e2589ffc2f8bc1.patch";
                hash = "sha256-HCaPEQBgpUsrRrkUujrRE5gDSj6daK5UrSQyUu0W23g=";
              })
            ];
        }));
    })
  ];
}
