# flake-parts — den framework wiring.
{inputs, ...}: {
  # den has no nixpkgs input, so there is nothing to `follows`.
  tack.inputs.den = {
    url = "github:denful/den";
    group = "infra";
  };

  imports = [inputs.den.flakeModule];
}
