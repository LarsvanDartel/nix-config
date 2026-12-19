# k8s.immich — photo library with kanidm login (upstream chart, own CNPG database), on endeavour's k3s.
{den, ...}: let
  stage = "live";
  live = stage == "live";

  edge = import ./_edge.nix;
  media = import ../services/_media.nix;
  charts = import ./_nixidy/charts.nix;
  static = import ./_nixidy/static-volume.nix;
  node = import ./_nixidy/node.nix;

  domain =
    if live
    then "immich.lvdar.nl"
    else edge.testDomain "immich";

  # The owner of the data on the host; pinned once the NixOS service is gone.
  uid = 980;

  # Immich keeps absolute paths in its database, so the pod mounts the library where the host has it.
  mediaDir = "${media.root}/library/images";
  testDir = "/tank/k8s-test/immich";

  # The host's release or newer; the chart's own appVersion is older.
  version = "v3.4.2";

  # vchord 1.1.1 as on the host; the image carries pgvector, cube and earthdistance.
  database = {
    name = "immich-db";
    image = "ghcr.io/tensorchord/cloudnative-vectorchord:18-1.1.1";
  };
  dumpDir = "/persist/var/backup/cnpg";

  # Test: new writes land in an empty copy, the originals stay read-only underneath.
  data = static.mk "immich" "data" (
    if live
    then mediaDir
    else "${testDir}/data"
  );
  originals = static.mk "immich" "originals" "${mediaDir}/upload";
  dumpClaim = static.claimName "immich" "db-dump" dumpDir;

  fromDb = key: {
    valueFrom.secretKeyRef = {
      name = "${database.name}-app";
      inherit key;
    };
  };
in {
  den.aspects.k8s.immich = {
    includes = [
      den.aspects.services.k3s
      den.aspects.services.media
    ];

    netbird-service = {host, ...}: {
      immich = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    kanidm-provision = {
      groups = {
        immich-users = {
          overwriteMembers = false;
          members = ["lvdar"];
        };
        immich-admin.members = ["lvdar"];
      };
      oauth2.immich = {
        displayName = "Immich";
        originUrl = [
          "app.immich:///oauth-callback"
          "https://${domain}/auth/login"
          "https://${domain}/user-settings"
        ];
        originLanding = "https://${domain}";
        scopeMaps.immich-users = ["openid" "profile" "email"];
        claimMaps.immich_groups = {
          joinType = "array";
          valuesByGroup.immich-admin = ["admin"];
        };
      };
    };

    nixos = {
      config,
      lib,
      ...
    }: let
      # Not cosmos.k8s.secrets: immich reads its OAuth secret only from the config file, so the whole file is the Secret.
      secret = "k8s/immich/immich-config/oauth-client-secret";
    in {
      sops = {
        secrets.${secret}.key = "keys/immich/oauth-client-secret";

        templates."k8s-immich-immich-config.json" = {
          path = "${config.cosmos.k8s.manifestDir}/secret-immich-immich-config.yaml";
          restartUnits = ["k3s.service"];
          content = builtins.toJSON {
            apiVersion = "v1";
            kind = "List";
            items = [
              {
                apiVersion = "v1";
                kind = "Namespace";
                metadata.name = "immich";
              }
              {
                apiVersion = "v1";
                kind = "Secret";
                metadata = {
                  name = "immich-config";
                  namespace = "immich";
                };
                # The chart mounts it as /config/immich-config.yaml; JSON is YAML.
                stringData."immich-config.yaml" = builtins.toJSON {
                  newVersionCheck.enabled = false;
                  server.externalDomain = "https://${domain}";
                  oauth = {
                    enabled = true;
                    autoLaunch = true;
                    buttonText = "Login with Kanidm";
                    clientId = "immich";
                    clientSecret = config.sops.placeholder.${secret};
                    issuerUrl = "https://auth.lvdar.nl/oauth2/openid/immich";
                    roleClaim = "immich_groups";
                    signingAlgorithm = "ES256";
                  };
                  passwordLogin.enabled = false;
                };
              }
            ];
          };
        };
      };

      users = lib.mkIf live {
        users.immich = {
          isSystemUser = true;
          inherit uid;
          group = "media";
        };
      };

      cosmos.k8s.applications.immich = {lib, ...}: {
        helm.releases.immich = {
          chart = lib.helm.downloadHelmChart charts.immich;
          # The chart's values schema $refs a URL the build sandbox can't fetch; the Capabilities make its route render as gateway v1.
          extraOpts = ["--skip-schema-validation" "--api-versions" "gateway.networking.k8s.io/v1/HTTPRoute"];
          values = {
            controllers.main.containers.main.image.tag = version;

            immich = {
              configurationKind = "Secret";
              existingConfiguration = "immich-config";
              persistence.library.existingClaim = data.claim;
            };

            valkey = {
              enabled = true;
              defaultPodOptions = {
                hostUsers = false;
                securityContext.seccompProfile.type = "RuntimeDefault";
              };
            };

            # CPU, as on the host: v3.4.2 has no openvino image.
            machine-learning.defaultPodOptions = {
              hostUsers = false;
              securityContext.seccompProfile.type = "RuntimeDefault";
            };

            server = {
              # The host's user namespace: the device plugin's render node and the library's owner.
              defaultPodOptions.securityContext = {
                runAsUser = uid;
                runAsGroup = media.gid;
                supplementalGroups = [media.gid];
                seccompProfile.type = "RuntimeDefault";
              };

              controllers.main.containers.main = {
                env =
                  {
                    IMMICH_MEDIA_LOCATION = mediaDir;
                    DB_HOSTNAME = fromDb "host";
                    DB_USERNAME = fromDb "username";
                    DB_PASSWORD = fromDb "password";
                    DB_DATABASE_NAME = fromDb "dbname";
                  }
                  # The read-only originals fail the startup write check on their `.immich` marker.
                  // lib.optionalAttrs (!live) {IMMICH_IGNORE_MOUNT_CHECK_ERRORS = "true";};
                resources.limits.${node.gpu.resource} = 1;
              };

              persistence = {
                data.globalMounts = [{path = mediaDir;}];
                originals = lib.mkIf (!live) {
                  enabled = true;
                  existingClaim = originals.claim;
                  globalMounts = [
                    {
                      path = "${mediaDir}/upload";
                      readOnly = true;
                    }
                  ];
                };
              };

              # Envoy's default 15s route timeout would cut uploads and video streams.
              route.main = {
                enabled = true;
                parentRefs = [edge.parentRef];
                hostnames = [domain];
                rules = [
                  {
                    backendRefs = [{identifier = "main";}];
                    timeouts.request = "0s";
                  }
                ];
              };
            };
          };
        };

        resources = lib.mkMerge [
          data.resources
          (lib.mkIf (!live) originals.resources)
          (static.resources dumpClaim dumpDir "1Ti")
          {
            # One server at a time: the chart's rolling update would run two against one library and database.
            deployments.immich-server.spec.strategy.type = lib.mkForce "Recreate";

            # Mirrors the webApp template's postgres block; only the image, extensions and preload differ.
            clusters.${database.name}.spec = {
              instances = 1;
              imageName = database.image;
              storage = {
                storageClass = "local-path";
                size = "20Gi";
              };
              bootstrap.initdb = {
                database = "immich";
                owner = "immich";
                postInitApplicationSQL = map (e: "CREATE EXTENSION IF NOT EXISTS ${e} CASCADE;") ["vchord" "vector" "cube" "earthdistance"];
              };
              postgresql.shared_preload_libraries = ["vchord.so"];
              monitoring.enablePodMonitor = true;
            };

            cronJobs."${database.name}-dump".spec = {
              schedule = "30 1 * * *";
              concurrencyPolicy = "Forbid";
              jobTemplate.spec.template.spec = {
                restartPolicy = "OnFailure";
                hostUsers = false;
                # Root, so it can write the root-only dump directory the host's restic reads.
                securityContext = {
                  runAsUser = 0;
                  runAsGroup = 0;
                  seccompProfile.type = "RuntimeDefault";
                };
                containers.dump = {
                  inherit (database) image;
                  command = [
                    "sh"
                    "-c"
                    ''pg_dump -Fc "$uri" > /backup/immich.dump.tmp && mv /backup/immich.dump.tmp /backup/immich.dump''
                  ];
                  env.uri = fromDb "uri";
                  volumeMounts."/backup".name = "backup";
                };
                volumes.backup.persistentVolumeClaim.claimName = dumpClaim;
              };
            };
          }
        ];
      };
    };
  };
}
