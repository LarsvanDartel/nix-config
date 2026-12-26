# taskwarrior3 — drop cxxbridge-cmd's own Cargo.lock, which wants a newer clap than taskwarrior vendors.
{...}: {
  nixpkgs.overlays = [
    (_final: prev: {
      taskwarrior3 =
        prev.lib.warnIf (prev.taskwarrior3.version != "3.6.0") ''
          modules/pkgs/taskwarrior-cxxbridge-lock.nix: nixpkgs' taskwarrior3 is now ${prev.taskwarrior3.version}.
          Check whether it builds unpatched; delete this file or bump this guard.
        ''
        (prev.taskwarrior3.overrideAttrs (old: {
          postPatch =
            (old.postPatch or "")
            + ''
              rm "$cargoDepsCopy"/*/cxxbridge-cmd-*/Cargo.lock
            '';
        }));
    })
  ];
}
