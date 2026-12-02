# docs — the mdBook in docs/: `nix build .#docs`; live preview `mdbook serve docs` in the devshell.
{
  cosmosLib,
  config,
  ...
}: let
  inherit (config.flake) topology;
in {
  perSystem = {
    config,
    pkgs,
    system,
    ...
  }: {
    # The diagrams are rendered at build time, never committed; `mdbook serve` shows them as missing.
    packages.docs = pkgs.runCommand "cosmos-docs" {nativeBuildInputs = [pkgs.mdbook];} ''
      cp -r ${cosmosLib.get-flake-path "docs"} book
      chmod -R u+w book
      cp -r ${topology.${system}.config.output} book/src/topology
      mdbook build book --dest-dir $out
    '';
    # Fails on a SUMMARY entry without a file (create-missing = false).
    checks.docs = config.packages.docs;
  };
}
