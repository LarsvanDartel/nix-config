# k8s.jellyfin — media server with hardware transcoding and login through kanidm (upstream chart), on endeavour's k3s.
{den, ...}: let
  stage = "test";
  live = stage == "live";

  edge = import ./_edge.nix;
  charts = import ./_nixidy/charts.nix;
  static = import ./_nixidy/static-volume.nix;
  node = import ./_nixidy/node.nix;

  domain =
    if live
    then "jellyfin.lvdar.nl"
    else edge.testDomain "jellyfin";

  # The owner of the data on the host and the media group; pinned once the NixOS service is gone.
  uid = 991;
  gid = 988;
  mediaGid = 987;

  port = 8096;
  # The host's release or newer.
  version = "12.4";

  # The database (image paths under metadata/) and system.xml hold these absolute paths, so the pod keeps them.
  stateDir = "/var/lib/jellyfin";
  cacheDir = "/var/cache/jellyfin";
  libraryDir = "/tank/media/library";

  state = static.mk "jellyfin" "state" (
    if live
    then "/persist/var/lib/jellyfin"
    else "/tank/k8s-test/jellyfin/config"
  );
  library = static.mk "jellyfin" "library" libraryDir;
in {
  den.aspects.k8s.jellyfin = {
    includes = [den.aspects.services.k3s];

    netbird-service = edge.testService "jellyfin";

    kanidm-provision = edge.testOrigin {
      client = "jellyfin";
      urls = ["https://${domain}/sso/OID/redirect/kanidm"];
    };

    nixos.cosmos.k8s.applications.jellyfin = {lib, ...}: {
      helm.releases.jellyfin = {
        chart = lib.helm.downloadHelmChart charts.jellyfin;
        values = {
          image.tag = version;
          deploymentStrategy.type = "Recreate";

          # No hostUsers in the chart's pod: it keeps the host's user namespace, which the render node and the owner's uid need.
          podSecurityContext = {
            runAsUser = uid;
            runAsGroup = gid;
            supplementalGroups = [mediaGid];
            seccompProfile.type = "RuntimeDefault";
          };

          resources.limits.${node.gpu.resource} = 1;

          # The chart's /config and /media are unused: both live at the host's paths below.
          persistence = {
            config.enabled = false;
            media.enabled = false;
          };

          jellyfin.env = lib.mapAttrsToList (name: value: {inherit name value;}) {
            JELLYFIN_DATA_DIR = stateDir;
            JELLYFIN_CONFIG_DIR = "${stateDir}/config";
            JELLYFIN_LOG_DIR = "${stateDir}/log";
            JELLYFIN_CACHE_DIR = cacheDir;
            TZ = "Europe/Amsterdam";
          };

          volumes = [
            {
              name = "state";
              persistentVolumeClaim.claimName = state.claim;
            }
            {
              name = "library";
              persistentVolumeClaim.claimName = library.claim;
            }
            {
              name = "cache-host";
              emptyDir = {};
            }
          ];

          volumeMounts = [
            {
              name = "state";
              mountPath = stateDir;
            }
            {
              name = "library";
              mountPath = libraryDir;
              readOnly = !live;
            }
            {
              name = "cache-host";
              mountPath = cacheDir;
            }
          ];
        };
      };

      resources = lib.mkMerge [
        state.resources
        library.resources
        {
          # Not the chart's route: Envoy's default 15s route timeout would cut every stream.
          httpRoutes.jellyfin.spec = {
            parentRefs = [edge.parentRef];
            hostnames = [domain];
            rules = [
              {
                backendRefs = [
                  {
                    name = "jellyfin";
                    inherit port;
                  }
                ];
                timeouts.request = "0s";
              }
            ];
          };
        }
      ];
    };
  };
}
