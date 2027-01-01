# charts — the Helm charts the k8s applications render, as lib.helm.downloadHelmChart arguments.
{
  envoyGateway = {
    repo = "oci://docker.io/envoyproxy";
    chart = "gateway-helm";
    version = "v1.10.1";
    chartHash = "sha256-nlhmZkfkOpZxaCJ136YApyiDeBlaZWZgGxb3Ru24Y4w=";
  };

  cnpg = {
    repo = "https://cloudnative-pg.github.io/charts";
    chart = "cloudnative-pg";
    version = "0.30.0";
    chartHash = "sha256-D9yTQtX2760EGI2pER91AaVtvy6GyUL1O1tF0fjoVsA=";
  };

  sopsSecretsOperator = {
    repo = "https://isindir.github.io/sops-secrets-operator/";
    chart = "sops-secrets-operator";
    version = "0.28.1";
    chartHash = "sha256-CQtkd43Tmu9eT5aLzueiZYBihw9nG13ewLm9dtKTk2o=";
  };

  prometheusOperatorCrds = {
    repo = "https://prometheus-community.github.io/helm-charts";
    chart = "prometheus-operator-crds";
    version = "33.0.2";
    chartHash = "sha256-bQpYEZXSzbdqfdhY7cxdOFDfppU8TFSI4nbt9GS+3pE=";
  };

  kubeStateMetrics = {
    repo = "https://prometheus-community.github.io/helm-charts";
    chart = "kube-state-metrics";
    version = "9.2.0";
    chartHash = "sha256-JNvrrDpAIGfjC9H35SLe7Nc1HdNX87Br8urNZcEsYgk=";
  };

  alloy = {
    repo = "https://grafana.github.io/helm-charts";
    chart = "alloy";
    version = "1.16.1";
    chartHash = "sha256-bGGp68oL0e+IiEDx8R26KPP00YBRotdGw45QAVpls4k=";
  };

  genericDevicePlugin = {
    repo = "oci://ghcr.io/squat/charts";
    chart = "generic-device-plugin";
    version = "0.2.0";
    chartHash = "sha256-CtDjoyjrT2VRdNxq0GVKBZdEEdRb25Y5NOpuT029f8s=";
  };

  taskchampion = {
    repo = "https://gothenburgbitfactory.github.io/taskchampion-sync-server";
    chart = "taskchampion-sync-server";
    version = "0.2.1";
    chartHash = "sha256-JK1JlgpUN+wVHNsY9xs6/NIB6eXSmcQpSCrh+zUEr3c=";
  };

  minecraft = {
    repo = "https://itzg.github.io/minecraft-server-charts";
    chart = "minecraft";
    version = "5.4.1";
    chartHash = "sha256-ZI2du8tHNCiQdUoAPLBEKnlMgyw0NRK9kYp6KYcPXtQ=";
  };

  mcRouter = {
    repo = "https://itzg.github.io/minecraft-server-charts";
    chart = "mc-router";
    version = "1.5.1";
    chartHash = "sha256-dORNY6zD5vcT8jzBmsfjW7dXjHd7M/zgss9CSVmeL+c=";
  };

  immich = {
    repo = "oci://ghcr.io/immich-app/immich-charts";
    chart = "immich";
    version = "0.13.4";
    chartHash = "sha256-Nj9kifEjGhulJ2+9ktv58wAFYiCLuxH9Q04TOyKC4x8=";
  };

  certManager = {
    repo = "https://charts.jetstack.io";
    chart = "cert-manager";
    version = "v1.22.0";
    chartHash = "sha256-wYVQXFLx1hxiNo70Q5FojZ4TEjRYM54swDegXXjJ0f0=";
  };

  jellyfin = {
    repo = "https://jellyfin.github.io/jellyfin-helm";
    chart = "jellyfin";
    version = "3.7.0";
    chartHash = "sha256-hyWX314xw0ftC5WMVDziCwqE8lr50jESXOU6DEGBKb0=";
  };
}
