# k8s.sops-secrets — the sops-secrets-operator, which decrypts each app's SopsSecret into its Secret, on endeavour's k3s.
{den, ...}: let
  charts = import ./_nixidy/charts.nix;
in {
  den.aspects.k8s.sops-secrets = {
    includes = [den.aspects.services.k3s];

    nixos = {config, ...}: {
      sops = {
        secrets."k8s/sops-operator-age-key".generate = {
          rule = "script";
          script = "age-keygen -pq 2>/dev/null | base64 -w0";
        };

        # The operator's identity; k3s applies it before Argo syncs the operator. Stored base64, so the multi-line key survives the JSON template.
        templates."k8s-sops-operator-age-key.json" = {
          path = "${config.cosmos.k8s.manifestDir}/secret-sops-secrets-operator-age-key.yaml";
          restartUnits = ["k3s.service"];
          content = builtins.toJSON {
            apiVersion = "v1";
            kind = "List";
            items = [
              {
                apiVersion = "v1";
                kind = "Namespace";
                metadata.name = "sops-secrets-operator";
              }
              {
                apiVersion = "v1";
                kind = "Secret";
                metadata = {
                  name = "sops-age-key-file";
                  namespace = "sops-secrets-operator";
                };
                data.key = config.sops.placeholder."k8s/sops-operator-age-key";
              }
            ];
          };
        };
      };

      cosmos.k8s.isolation.sops-secrets = {
        namespace = "sops-secrets-operator";
        kubeApi = true;
      };

      cosmos.k8s.applications.sops-secrets = {lib, ...}: {
        namespace = "sops-secrets-operator";
        annotations."argocd.argoproj.io/sync-wave" = "20";
        helm.releases.sops-secrets-operator = {
          chart = lib.helm.downloadHelmChart charts.sopsSecretsOperator;
          values = {
            secretsAsFiles = [
              {
                mountPath = "/etc/sops-age-key-file";
                name = "sops-age-key-file";
                secretName = "sops-age-key-file";
              }
            ];
            extraEnv = [
              {
                name = "SOPS_AGE_KEY_FILE";
                value = "/etc/sops-age-key-file/key";
              }
            ];
          };
        };
      };
    };
  };
}
