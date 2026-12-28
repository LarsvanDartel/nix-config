# k8s.monitoring — kube-state-metrics and an Alloy DaemonSet shipping pod logs and monitor scrapes to the host's Loki and Prometheus.
{den, ...}: let
  charts = import ./_nixidy/charts.nix;
  node = import ./_nixidy/node.nix;
  namespace = "monitoring";
in {
  den.aspects.k8s.monitoring = {
    includes = [den.aspects.services.k3s];

    nixos = {config, ...}: let
      inherit (config.cosmos.k8s) nodeAddress;
      lokiUrl = "http://${nodeAddress}:${toString config.cosmos.services.alloy.lokiPort}/loki/api/v1/push";
      prometheusUrl = "http://${nodeAddress}:${toString config.cosmos.services.prometheus.port}/api/v1/write";
    in {
      cosmos.k8s.isolation.alloy = {
        inherit namespace;
        kubeApi = true;
        cluster = true;
        # Prometheus, Loki and Hubble's metrics.
        host = [config.cosmos.services.prometheus.port config.cosmos.services.alloy.lokiPort 9965];
      };

      cosmos.k8s.applications = {
        # Before every chart with a ServiceMonitor or PodMonitor.
        prometheus-operator-crds = {lib, ...}: {
          inherit namespace;
          annotations."argocd.argoproj.io/sync-wave" = "10";
          helm.releases.prometheus-operator-crds.chart = lib.helm.downloadHelmChart charts.prometheusOperatorCrds;
          # Alloy reads /var/log/pods through a hostPath.
          resources.namespaces.${namespace}.metadata.labels."pod-security.kubernetes.io/enforce" = "privileged";
        };

        kube-state-metrics = {lib, ...}: {
          inherit namespace;
          createNamespace = false;
          annotations."argocd.argoproj.io/sync-wave" = "20";
          helm.releases.kube-state-metrics = {
            chart = lib.helm.downloadHelmChart charts.kubeStateMetrics;
            # honorLabels: its metrics' namespace and pod are the object's, not the exporter's own.
            values.prometheus.monitor = {
              enabled = true;
              http.honorLabels = true;
            };
          };
        };

        alloy = {lib, ...}: {
          inherit namespace;
          createNamespace = false;
          annotations."argocd.argoproj.io/sync-wave" = "30";
          helm.releases.alloy = {
            chart = lib.helm.downloadHelmChart charts.alloy;
            values = {
              controller.type = "daemonset";
              alloy = {
                mounts.varlog = true;
                configMap.content = ''
                  discovery.kubernetes "pods" {
                    role = "pod"
                    selectors {
                      role  = "pod"
                      field = "spec.nodeName=${node.name}"
                    }
                  }

                  discovery.relabel "pods" {
                    targets = discovery.kubernetes.pods.targets
                    rule {
                      source_labels = ["__meta_kubernetes_namespace"]
                      target_label  = "namespace"
                    }
                    rule {
                      source_labels = ["__meta_kubernetes_pod_name"]
                      target_label  = "pod"
                    }
                    rule {
                      source_labels = ["__meta_kubernetes_pod_container_name"]
                      target_label  = "container"
                    }
                    rule {
                      source_labels = ["__meta_kubernetes_pod_uid", "__meta_kubernetes_pod_container_name"]
                      separator     = "/"
                      target_label  = "__path__"
                      replacement   = "/var/log/pods/*$1/*.log"
                    }
                  }

                  local.file_match "pods" {
                    path_targets = discovery.relabel.pods.output
                  }

                  loki.source.file "pods" {
                    targets    = local.file_match.pods.targets
                    forward_to = [loki.process.pods.receiver]
                  }

                  loki.process "pods" {
                    stage.cri {}
                    forward_to = [loki.write.host.receiver]
                  }

                  loki.write "host" {
                    endpoint {
                      url = "${lokiUrl}"
                    }
                    external_labels = {
                      host = "${node.name}",
                      job  = "kubernetes",
                    }
                  }

                  prometheus.operator.servicemonitors "all" {
                    forward_to = [prometheus.remote_write.host.receiver]
                  }

                  prometheus.operator.podmonitors "all" {
                    forward_to = [prometheus.remote_write.host.receiver]
                  }

                  prometheus.remote_write "host" {
                    endpoint {
                      url = "${prometheusUrl}"
                    }
                  }
                '';
              };
            };
          };

          # The argo-cd chart renders its own only when the CRD existed at install.
          resources.serviceMonitors.argocd = {
            metadata.namespace = "argocd";
            spec = {
              selector.matchLabels."app.kubernetes.io/name" = "argocd-metrics";
              endpoints = [{port = "http-metrics";}];
            };
          };
        };
      };
    };
  };
}
