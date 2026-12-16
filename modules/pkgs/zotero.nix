# zotero — nixpkgs' zotero with its bundled Firefox ESR 140 runtime let through the insecure check: upstream Zotero 10 ships the same ESR.
{...}: {
  nixpkgs.overlays = [
    (_final: prev: {
      zotero =
        prev.lib.warnIf (prev.zotero.version != "10.0.10") ''
          modules/pkgs/zotero.nix: nixpkgs' zotero is now ${prev.zotero.version}.
          If it no longer bundles firefox-esr-140-bin (Zotero 11 moves to ESR 153), delete this file; else bump this guard.
        ''
        (prev.zotero.override {
          # Only the runtime goes through callPackage; anything else keeps its insecure marking.
          callPackage = path: args: let
            pkg = prev.callPackage path args;
          in
            if pkg.pname or "" == "firefox-esr-140-bin-unwrapped"
            then pkg.overrideAttrs (old: {meta = old.meta // {knownVulnerabilities = [];};})
            else pkg;
        });
    })
  ];
}
