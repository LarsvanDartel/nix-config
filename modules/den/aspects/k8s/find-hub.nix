# k8s.find-hub — GoogleFindMyToolsWebUi, forwarding Find Hub trackers to Traccar, gated by NetBird, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;

  domain = "find-hub.lvdar.nl";
  port = 4321;
  stateDir = "/persist/var/lib/find-hub";
in {
  den.aspects.k8s.find-hub = {
    includes = [den.aspects.services.k3s];

    # Gated: it holds Google tokens and live locations and has no login.
    netbird-service = {host, ...}: {
      find-hub.targets = edge.targets {inherit host;};
    };

    kanidm-provision = edge.meshOrigin ["find-hub"] (import ../services/_netbird-groups.nix "netbird-find-hub");

    nixos = {
      # Root in the pod: the sign-in browser is installed with apt on demand.
      systemd.tmpfiles.rules = ["d ${stateDir} 0700 root root - -"];

      # The Google sign-in and the forwarding setup.
      cosmos.services.restic.paths = [stateDir];

      cosmos.k8s = {
        secrets.find-hub.find-hub.data.SECRETS_ENCRYPTION_KEY.key = "find-hub/secrets-key";

        isolation.find-hub = {
          edge = [port];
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
            hostnames = [domain];
            # The sign-in browser and live updates are WebSockets; Envoy's 15 s default would cut them.
            requestTimeout = "0s";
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
