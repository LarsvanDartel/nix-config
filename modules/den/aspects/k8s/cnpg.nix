# k8s.cnpg — the CloudNativePG operator, which runs each app's own Postgres cluster, on endeavour's k3s.
{den, ...}: let
  charts = import ./_nixidy/charts.nix;
in {
  den.aspects.k8s.cnpg = {
    includes = [den.aspects.services.k3s];

    nixos.cosmos.k8s.isolation.cnpg = {
      namespace = "cnpg-system";
      kubeApi = true;
      cluster = true;
    };

    nixos.cosmos.k8s.applications.cnpg = {lib, ...}: {
      namespace = "cnpg-system";
      annotations."argocd.argoproj.io/sync-wave" = "20";
      helm.releases.cnpg.chart = lib.helm.downloadHelmChart charts.cnpg;
    };
  };
}
