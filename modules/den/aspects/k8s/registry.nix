# k8s.registry — the zot image registry for config-built images, on endeavour's k3s.
{den, ...}: let
  static = import ./_nixidy/static-volume.nix;

  port = 5000;
  # Not 5000: kavita listens there on the host, and a NodePort on the same address would shadow it.
  nodePort = 5500;
  # The owner of /tank/registry; nothing else on the host uses it.
  uid = 945;
  dataDir = "/tank/registry";
  data = static.mk "registry" "data" dataDir;

  labels."app.kubernetes.io/name" = "registry";

  # Anonymous read for the node's containerd; the one pusher is the host's seed unit.
  zotConfig = {
    distSpecVersion = "1.1.0";
    storage = {
      rootDirectory = "/var/lib/registry";
      gc = true;
      gcDelay = "1h";
      gcInterval = "24h";
      dedupe = true;
    };
    http = {
      address = "0.0.0.0";
      port = toString port;
      auth.htpasswd.path = "/auth/htpasswd";
      accessControl.repositories."**" = {
        anonymousPolicy = ["read"];
        policies = [
          {
            users = ["pusher"];
            actions = ["read" "create" "update" "delete"];
          }
        ];
        defaultPolicy = [];
      };
    };
    log.level = "info";
  };
in {
  den.aspects.k8s.registry = {
    includes = [den.aspects.services.k3s];

    nixos = {
      users = {
        users.registry = {
          isSystemUser = true;
          inherit uid;
          group = "registry";
        };
        groups.registry.gid = uid;
      };

      systemd.tmpfiles.rules = ["d ${dataDir} 0750 ${toString uid} ${toString uid} -"];

      cosmos.k8s = {
        secrets.registry.registry.data.htpasswd.key = "keys/registry/htpasswd";

        applications.registry = {lib, ...}: {
          # Before the apps (50): their images are pulled from here.
          annotations."argocd.argoproj.io/sync-wave" = "20";

          resources = lib.mkMerge [
            data.resources
            {
              configMaps.zot-config.data."config.json" = builtins.toJSON zotConfig;

              deployments.registry.spec = {
                replicas = 1;
                strategy.type = "Recreate";
                selector.matchLabels = labels;
                template = {
                  metadata.labels = labels;
                  spec = {
                    hostUsers = false;
                    enableServiceLinks = false;
                    priorityClassName = "critical-apps";
                    securityContext = {
                      seccompProfile.type = "RuntimeDefault";
                      runAsUser = uid;
                      runAsGroup = uid;
                    };
                    containers.registry = {
                      image = "ghcr.io/project-zot/zot-linux-amd64:v2.1.22";
                      args = ["serve" "/etc/zot/config.json"];
                      ports.http.containerPort = port;
                      volumeMounts = {
                        "/etc/zot" = {
                          name = "config";
                          readOnly = true;
                        };
                        "/auth" = {
                          name = "auth";
                          readOnly = true;
                        };
                        "/var/lib/registry".name = "data";
                      };
                    };
                    volumes = {
                      config.configMap.name = "zot-config";
                      auth.secret.secretName = "registry";
                      data.persistentVolumeClaim.claimName = data.claim;
                    };
                  };
                };
              };

              # Only the node's mesh/LAN address: kube-proxy binds NodePorts there, and there is no public route.
              services.registry.spec = {
                type = "NodePort";
                externalTrafficPolicy = "Local";
                selector = labels;
                ports.http = {
                  inherit port nodePort;
                  targetPort = port;
                };
              };
            }
          ];
        };
      };
    };
  };
}
