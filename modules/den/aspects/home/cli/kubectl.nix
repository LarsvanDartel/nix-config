# home.kubectl — kubectl and a kubeconfig for endeavour's k3s, logging in through kanidm.
{...}: {
  den.aspects.home.kubectl.homeManager = {
    config,
    pkgs,
    ...
  }: let
    issuer = "https://auth.lvdar.nl/oauth2/openid/kubernetes";
  in {
    home.packages = [pkgs.kubectl pkgs.kubelogin-oidc];

    # Hand-synced with the cluster: a restore from backup makes a new CA, so fetch it again
    # (/var/lib/rancher/k3s/server/tls/server-ca.crt on endeavour).
    home.file.".kube/endeavour-ca.crt".source = ./_kube/endeavour-ca.crt;

    # JSON is valid YAML. kubectl does not expand `~`, hence the absolute CA path.
    home.file.".kube/config".text = builtins.toJSON {
      apiVersion = "v1";
      kind = "Config";
      current-context = "endeavour";
      clusters = [
        {
          name = "endeavour";
          cluster = {
            server = "https://endeavour.nb.lvdar.nl:6443";
            certificate-authority = "${config.home.homeDirectory}/.kube/endeavour-ca.crt";
          };
        }
      ];
      contexts = [
        {
          name = "endeavour";
          context = {
            cluster = "endeavour";
            user = "lvdar";
          };
        }
      ];
      users = [
        {
          name = "lvdar";
          user.exec = {
            apiVersion = "client.authentication.k8s.io/v1beta1";
            command = "${pkgs.kubelogin-oidc}/bin/kubectl-oidc_login";
            interactiveMode = "IfAvailable";
            args = [
              "get-token"
              "--oidc-issuer-url=${issuer}"
              "--oidc-client-id=kubernetes"
              "--oidc-extra-scope=profile"
              "--oidc-extra-scope=email"
              "--oidc-extra-scope=kubernetes_groups"
            ];
          };
        }
      ];
    };
  };
}
