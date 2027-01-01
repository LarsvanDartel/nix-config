# k8s.find-hub — GoogleFindMyToolsWebUi, forwarding Find Hub trackers to Traccar, gated by NetBird, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;

  domain = "find-hub.lvdar.nl";
  port = 4321;
  stateDir = "/persist/var/lib/find-hub";
in {
  den.aspects.k8s.find-hub = {
    includes = [den.aspects.services.k3s];

    mesh-dns-record = edge.meshDns ["find-hub.lvdar.nl"];

    kanidm-provision = edge.meshOrigin ["find-hub"] {};

    nixos = {
      # Root in the pod: the sign-in browser is installed with apt on demand.
      systemd.tmpfiles.rules = ["d ${stateDir} 0700 root root - -"];

      # The Google sign-in and the forwarding setup.
      cosmos.services.restic.paths = [stateDir];

      cosmos.k8s = {
        secrets.find-hub.find-hub.data.SECRETS_ENCRYPTION_KEY.key = "find-hub/secrets-key";

        secrets.find-hub.mesh-oidc = edge.gateSecret "find-hub";
        tls.find-hub.gate = edge.gate {"find-hub.lvdar.nl" = "find-hub.find-hub.svc:80";};

        isolation.find-hub = {
          edge = [8443];
          to = {
            traccar = [5055];
            # The broker, for Home Assistant's locate and ring buttons.
            zigbee2mqtt = [1883];
          };
          internet = true;
        };

        applications.find-hub = {lib, ...}: {
          templates.webApp.find-hub = {
            image = "ghcr.io/p6g9yhk6/googlefindmytools:2.6.0";
            inherit port;
            envFrom = ["find-hub"];
            volumes.data = {
              path = stateDir;
              mountPath = "/data";
            };
            env = {
              TZ = "Europe/Amsterdam";
              TRUSTED_ORIGINS = domain;
            };
          };

          # The sign-in browser's shared memory and its runtime install.
          resources.deployments.find-hub.spec.template.spec = {
            volumes = {
              shm.emptyDir = {
                medium = "Memory";
                sizeLimit = "1Gi";
              };
              browser.emptyDir = {};
            };
            containers.find-hub.volumeMounts = lib.mkMerge [
              {
                "/dev/shm".name = "shm";
                "/run/gfmt-browser".name = "browser";
              }
            ];
          };
        };
      };
    };
  };
}
