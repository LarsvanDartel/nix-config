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
      make-shells.default.packages = [inputs'.nixidy.packages.default pkgs.hubble];

      # Fails when manifests/prod is stale: run `nixidy switch .#prod` in the dev shell.
      # SopsSecrets are encrypted at switch time, so only their file set is compared.
      checks.k8s-manifests = pkgs.runCommand "k8s-manifests" {} ''
        diff -r -x 'SopsSecret-*.yaml' ${prod.environmentPackage} ${../../manifests/prod}
        diff <(cd ${prod.environmentPackage} && find -L . -name 'SopsSecret-*.yaml' | sort) <(cd ${../../manifests/prod} && find . -name 'SopsSecret-*.yaml' | sort)
        touch $out
      '';
    };
}
