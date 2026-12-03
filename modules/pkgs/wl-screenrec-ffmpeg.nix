# wl-screenrec — built against the current ffmpeg instead of nixpkgs' ffmpeg_6, which carries hundreds of open CVEs.
{...}: {
  nixpkgs.overlays = [
    (_final: prev: {
      wl-screenrec =
        prev.lib.warnIf (prev.wl-screenrec.version != "0.3.2") ''
          modules/pkgs/wl-screenrec-ffmpeg.nix: nixpkgs' wl-screenrec is now ${prev.wl-screenrec.version}.
          Check whether it still takes ffmpeg_6; delete the override, or bump this guard.
        ''
        (prev.wl-screenrec.override {ffmpeg_6 = prev.ffmpeg;});
    })
  ];
}
