# k8s.cert-manager — certificates for the apps that end their own TLS, by DNS-01 through Cloudflare, on endeavour's k3s.
{den, ...}: let
  charts = import ./_nixidy/charts.nix;

  issuer = name: server: {
    apiVersion = "cert-manager.io/v1";
    kind = "ClusterIssuer";
    metadata.name = name;
    spec.acme = {
      inherit server;
      email = "admin@lvdar.nl";
      privateKeySecretRef.name = "${name}-account";
      solvers = [
        {
          dns01.cloudflare.apiTokenSecretRef = {
            name = "cloudflare";
            key = "token";
          };
        }
      ];
    };
  };
in {
  den.aspects.k8s.cert-manager = {
    includes = [den.aspects.services.k3s];

    # Envoy no longer sees these requests, so scans are found in the sidecars' access logs.
    nixos.imports = [
      (import ./_crowdsec.nix {
        container = "tls";
        collection = "crowdsecurity/nginx";
        type = "nginx";
      })
    ];

    nixos.cosmos.k8s = {
      secrets.cert-manager.cloudflare.data.token.key = "cloudflare/dns";

      isolation.cert-manager = {
        kubeApi = true;
        internet = true;
      };

      applications.cert-manager = {lib, ...}: {
        # Before the apps (50): their pods wait for the certificates.
        annotations."argocd.argoproj.io/sync-wave" = "20";
        helm.releases.cert-manager = {
          chart = lib.helm.downloadHelmChart charts.certManager;
          values = {
            crds.enabled = true;
            startupapicheck.enabled = false;
            # The home resolver answers mesh-only names itself, which would hide the challenge record.
            extraArgs = [
              "--dns01-recursive-nameservers-only"
              "--dns01-recursive-nameservers=1.1.1.1:53,9.9.9.9:53"
            ];
          };
        };
        yamls = map builtins.toJSON [
          (issuer "letsencrypt" "https://acme-v02.api.letsencrypt.org/directory")
          (issuer "letsencrypt-staging" "https://acme-staging-v02.api.letsencrypt.org/directory")
        ];
      };
    };
  };
}
