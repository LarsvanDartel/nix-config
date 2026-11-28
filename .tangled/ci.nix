# ci.nix — the flake's outputs with nix-secrets swapped for the stub, for keyless builds (`nix build -f .tangled/ci.nix <attr>`).
let
  src = builtins.fetchGit ../.;
  stub = "${src}/.tangled/nix-secrets-stub";
in
  import src {
    sourceInfo = src;
    tackOverrides.nix-secrets = (import "${stub}/flake.nix").outputs {} // {outPath = stub;};
  }
