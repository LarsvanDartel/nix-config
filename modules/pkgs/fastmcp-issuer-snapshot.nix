# fastmcp — skip a storage snapshot test that mcp's new `issuer` client field fails (built for mcp-nixos).
{lib, ...}: {
  nixpkgs.overlays = [
    (_final: prev: {
      pythonPackagesExtensions =
        prev.pythonPackagesExtensions
        ++ [
          (_pyfinal: pyprev: {
            fastmcp =
              lib.warnIf (pyprev.fastmcp.version != "3.4.7") ''
                modules/pkgs/fastmcp-issuer-snapshot.nix: nixpkgs' fastmcp is now ${pyprev.fastmcp.version}.
                Check whether test_storage_data_structure passes; delete this file or bump this guard.
              ''
              (pyprev.fastmcp.overridePythonAttrs (old: {
                disabledTests = (old.disabledTests or []) ++ ["test_storage_data_structure"];
              }));
          })
        ];
    })
  ];
}
