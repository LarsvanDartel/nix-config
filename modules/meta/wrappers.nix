# wrappers — nix-wrapper-modules, the library wrapped programs are built with; see docs/src/conventions.md#code.
{...}: {
  tack.inputs.nix-wrapper-modules = {
    url = "github:nix-community/nix-wrapper-modules";
    group = "infra";
  };
}
