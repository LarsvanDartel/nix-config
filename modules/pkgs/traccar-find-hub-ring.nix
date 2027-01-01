# traccar — patch: the Find Hub command sender rings a tracker (arm/disarm alarm) through GoogleFindMyToolsWebUi.
{...}: {
  nixpkgs.overlays = [
    (_final: prev: {
      traccar =
        prev.lib.warnIf (prev.traccar.version != "6.18.1") ''
          modules/pkgs/traccar-find-hub-ring.nix: nixpkgs' traccar is now ${prev.traccar.version}.
          Check whether FindHubCommandSender can play sounds itself; drop the patch or bump this guard.
        ''
        (prev.traccar.overrideAttrs (old: {
          patches = (old.patches or []) ++ [./_traccar/find-hub-ring.patch];
        }));
    })
  ];
}
