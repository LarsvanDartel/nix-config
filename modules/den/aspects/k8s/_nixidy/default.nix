# _nixidy — the prod nixidy environment: target, typed CRDs, the webApp template and endeavour's applications.
{
  endeavour,
  generators,
  lib,
  ...
}: let
  charts = import ./charts.nix;
in {
  nixidy = {
    target = import ./target.nix;
    appOfApps.name = "apps";
    defaults = {
      syncPolicy.autoSync = {
        enable = true;
        prune = true;
        selfHeal = true;
      };
      # Renders charts' ServiceMonitors and PodMonitors; k8s.monitoring installs the CRDs first.
      helm.extraOpts = ["--api-versions" "monitoring.coreos.com/v1"];
    };

    applicationImports = [
      (generators.fromChartCRDModule {
        name = "envoy-gateway";
        chartAttrs = charts.envoyGateway;
      })
      (generators.fromChartCRDModule {
        name = "cloudnative-pg";
        chartAttrs = charts.cnpg;
      })
      (generators.fromChartCRDModule {
        name = "prometheus-operator";
        chartAttrs = charts.prometheusOperatorCrds;
      })
    ];
  };

  templates.webApp = import ./web-app.nix {inherit lib;};

  applications =
    lib.mapAttrs (name: m: {
      imports = [
        m
        ({config, ...}: {
          resources = lib.mkIf config.createNamespace {
            namespaces.${config.namespace}.metadata.labels."pod-security.kubernetes.io/enforce" = lib.mkDefault "baseline";
          };
        })
      ];
      namespace = lib.mkDefault name;
      createNamespace = lib.mkDefault true;
      annotations."argocd.argoproj.io/sync-wave" = lib.mkDefault "50";
      # Server-side: client-side apply's last-applied annotation overflows on the large CRDs.
      syncPolicy = {
        syncOptions.serverSideApply = lib.mkDefault true;
        retry = lib.mkDefault {
          limit = 5;
          backoff = {
            duration = "30s";
            factor = 2;
            maxDuration = "5m";
          };
        };
      };
    })
    endeavour.cosmos.k8s.applications;
}
