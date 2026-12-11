# k8s.gpu — generic-device-plugin, offering the Arc render node to pods as a resource, on endeavour's k3s.
{den, ...}: let
  charts = import ./_nixidy/charts.nix;
  node = import ./_nixidy/node.nix;
in {
  den.aspects.k8s.gpu = {
    includes = [den.aspects.services.k3s];

    nixos = {config, ...}: let
      inherit (config.cosmos.hardware) arcRenderNode;
    in {
      # The chart pins its DaemonSet to kube-system.
      cosmos.k8s.applications.gpu = {lib, ...}: {
        namespace = "kube-system";
        createNamespace = false;
        annotations."argocd.argoproj.io/sync-wave" = "20";
        helm.releases.generic-device-plugin = {
          chart = lib.helm.downloadHelmChart charts.genericDevicePlugin;
          values = {
            # Upstream tags images by commit only.
            image = {
              tag = "674e90a";
              pullPolicy = "IfNotPresent";
            };
            # Mounted at renderD128 whatever the probe order made it on the host.
            devices = [
              {
                inherit (node.gpu) name;
                groups = [
                  {
                    count = 4;
                    paths = [
                      {
                        path = arcRenderNode;
                        mountPath = "/dev/dri/renderD128";
                      }
                    ];
                  }
                ];
              }
            ];
          };
        };
      };
    };
  };
}
