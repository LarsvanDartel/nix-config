# nixidy — renders endeavour's k8s applications into manifests/prod for Argo CD.
{
  config,
  inputs,
  withSystem,
  ...
}: let
  prod = withSystem "x86_64-linux" ({pkgs, ...}:
    inputs.nixidy.lib.mkEnv {
      inherit pkgs;
      modules = [../den/aspects/k8s/_nixidy];
      extraSpecialArgs.endeavour = config.flake.nixosConfigurations.endeavour.config;
    });
in {
  tack.inputs.nixidy = {
    url = "github:arnarg/nixidy";
    group = "infra";
  };

  flake.nixidyEnvs.x86_64-linux.prod = prod;

  perSystem = {
    inputs',
    lib,
    pkgs,
    system,
    ...
  }:
    lib.mkIf (system == "x86_64-linux") {
      make-shells.default.packages = [inputs'.nixidy.packages.default];

      # Fails when manifests/prod is stale: run `nixidy switch .#prod` in the dev shell.
      checks.k8s-manifests = pkgs.runCommand "k8s-manifests" {} ''
        diff -r ${prod.environmentPackage} ${../../manifests/prod} && touch $out
      '';
    };
}
