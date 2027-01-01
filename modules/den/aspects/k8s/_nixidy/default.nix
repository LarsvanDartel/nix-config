# _nixidy — the prod nixidy environment: target, typed CRDs, the webApp template and endeavour's applications.
{
  endeavour,
  generators,
  lib,
  pkgs,
  ...
}: let
  charts = import ./charts.nix;
  # Renders SopsSecrets from nix-secrets; see sops-secret.py.
  sopsSecretTool = pkgs.writers.writePython3Bin "k8s-sops-secret" {
    libraries = [pkgs.python3Packages.pyyaml];
    flakeIgnore = ["E501"];
  } (builtins.readFile ./sops-secret.py);
  secretValue = d:
    if d.template != null
    then d.template
    else endeavour.cosmos.k8s.sopsRef {inherit (d) key file;};
  sopsSecretsFor = name: secrets:
    lib.mapAttrs (n: s: {
      metadata.annotations."argocd.argoproj.io/sync-wave" = "-1";
      spec.secretTemplates = [
        {
          name = n;
          inherit (s) type;
          stringData = lib.mapAttrs (_: secretValue) (lib.filterAttrs (_: d: !d.base64) s.data);
          data = lib.mapAttrs (_: secretValue) (lib.filterAttrs (_: d: d.base64) s.data);
        }
      ];
    }) (secrets.${name} or {});

  tlsSidecar = import ./tls-sidecar.nix {inherit lib;};
  # One application's cosmos.k8s.tls entries, each as {resources, yamls}.
  tlsFor = name: namespace:
    lib.mapAttrsToList (deployment: e: tlsSidecar (e // {inherit namespace;} // {name = deployment;}))
    (endeavour.cosmos.k8s.tls.${name} or {});
in {
  nixidy = {
    target = import ./target.nix;
    postProcessors.sops-secrets = {
      match.kind = "SopsSecret";
      runtimeInputs = [sopsSecretTool pkgs.sops];
      command = "k8s-sops-secret --root ${endeavour.cosmos.security.sops.root} --recipients ${lib.concatStringsSep "," (import ./sops-recipients.nix)}";
    };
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
        name = "sops-secrets-operator";
        chartAttrs = charts.sopsSecretsOperator;
      })

      (generators.fromChartCRDModule {
        name = "prometheus-operator";
        chartAttrs = charts.prometheusOperatorCrds;
      })
    ];
  };

  templates.webApp = import ./web-app.nix {inherit lib;};

  applications = let
    secrets = endeavour.cosmos.k8s.secrets;
    apps = endeavour.cosmos.k8s.applications;
    unknown = builtins.attrNames (builtins.removeAttrs secrets (builtins.attrNames apps));
    isolation = import ./isolation.nix {
      inherit lib;
      inherit (endeavour.cosmos.k8s) isolation;
    };
    unknownIsolation = builtins.attrNames (builtins.removeAttrs isolation.policies (builtins.attrNames apps));
    unknownTls = builtins.attrNames (builtins.removeAttrs endeavour.cosmos.k8s.tls (builtins.attrNames apps));
  in
    lib.throwIf (unknown != []) "cosmos.k8s.secrets.${builtins.head unknown}: ${builtins.head unknown} must be an application name (its Secrets are rendered into that application)"
    (lib.throwIf (secrets != {} && !(apps ? "sops-secrets")) "cosmos.k8s.secrets are set but the sops-secrets application is not"
      (lib.throwIf (unknownIsolation != []) "cosmos.k8s.isolation.${builtins.head unknownIsolation}: not an application name (its policy is rendered into that application)"
        (lib.throwIf (unknownTls != []) "cosmos.k8s.tls.${builtins.head unknownTls}: not an application name" (lib.mapAttrs (name: m: {
            imports = [
              m
              ({config, ...}: {
                # A new app without an entry would be reachable by every pod.
                resources = lib.mkIf (lib.throwIf (config.createNamespace && !(builtins.elem config.namespace isolation.namespaces)) "application ${name}: namespace ${config.namespace} has no cosmos.k8s.isolation entry" config.createNamespace) {
                  namespaces.${config.namespace}.metadata.labels."pod-security.kubernetes.io/enforce" = lib.mkDefault "baseline";
                };
              })
              {resources.sopsSecrets = sopsSecretsFor name secrets;}
              {yamls = lib.optional (isolation.policies ? ${name}) isolation.policies.${name};}
              ({config, ...}: let
                ends = tlsFor name config.namespace;
              in {
                resources = lib.mkMerge (map (t: t.resources) ends);
                yamls = lib.concatMap (t: t.yamls) ends;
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
          apps))));
}
