# web-app — the webApp nixidy template: Deployment, Service, HTTPRoute, static PVs and an optional CNPG database.
{lib}: let
  inherit (lib) mkIf mkMerge mkOption optionalAttrs types;
  inherit (lib.attrsets) mapAttrs mapAttrs' mapAttrsToList nameValuePair;

  node = import ./node.nix;
  dumpPath = "/persist/var/backup/cnpg";

  # The path is in the name: a PV's local.path and a PVC's volumeName are immutable,
  # and the test-to-live switch changes the path.
  claimName = name: vol: path: "${name}-${vol}-${builtins.substring 0 8 (builtins.hashString "sha256" path)}";

  staticVolume = claim: path: size: {
    persistentVolumes.${claim}.spec = {
      capacity.storage = size;
      accessModes = ["ReadWriteOnce"];
      persistentVolumeReclaimPolicy = "Retain";
      storageClassName = "static";
      local.path = path;
      nodeAffinity.required.nodeSelectorTerms = [
        {
          matchExpressions = [
            {
              key = "kubernetes.io/hostname";
              operator = "In";
              values = [node.name];
            }
          ];
        }
      ];
    };

    persistentVolumeClaims.${claim}.spec = {
      storageClassName = "static";
      accessModes = ["ReadWriteOnce"];
      resources.requests.storage = size;
      volumeName = claim;
    };
  };
in {
  options = {
    image = mkOption {
      type = types.str;
      description = "Image with an explicit version tag.";
    };

    port = mkOption {
      type = types.port;
      description = "The container port the Service and HTTPRoute send to.";
    };

    hostnames = mkOption {
      type = types.listOf types.str;
      default = [];
      description = "Hostnames routed to the app through Gateway `edge`; empty means no HTTPRoute.";
    };

    env = mkOption {
      type = types.attrsOf types.str;
      default = {};
    };

    envFrom = mkOption {
      type = types.listOf types.str;
      default = [];
      description = "Secrets whose keys become environment variables.";
    };

    volumes = mkOption {
      type = types.attrsOf (types.submodule ({config, ...}: {
        options = {
          path = mkOption {
            type = types.str;
            description = "Host path of the static local PV.";
          };
          mountPath = mkOption {
            type = types.str;
            default = config.path;
          };
          readOnly = mkOption {
            type = types.bool;
            default = false;
          };
          size = mkOption {
            type = types.str;
            default = "1Ti";
            description = "Nominal: a local PV does not enforce it.";
          };
        };
      }));
      default = {};
    };

    runAs = mkOption {
      type = types.nullOr (types.submodule {
        options = {
          uid = mkOption {type = types.int;};
          gid = mkOption {type = types.int;};
        };
      });
      default = null;
      description = "Owner of the data paths, from `stat -c '%u %g'` on the host.";
    };

    supplementalGroups = mkOption {
      type = types.listOf types.int;
      default = [];
    };

    gpu = mkOption {
      type = types.bool;
      default = false;
      description = "Request the Arc render node from k8s.gpu's device plugin.";
    };

    hostUsers = mkOption {
      type = types.bool;
      default = false;
      description = "Run in the host's user namespace; only for pods an idmapped mount or a device breaks.";
    };

    postgres = mkOption {
      type = types.nullOr (types.submodule {
        options = {
          # Hand-synced with the cnpg chart's operator default, so the dump job's pg_dump matches.
          imageName = mkOption {
            type = types.str;
            default = "ghcr.io/cloudnative-pg/postgresql:19.0-system-trixie";
          };
          extensions = mkOption {
            type = types.listOf types.str;
            default = [];
          };
          sharedPreloadLibraries = mkOption {
            type = types.listOf types.str;
            default = [];
          };
        };
      });
      default = null;
      description = "A CNPG Cluster `<name>-db`, its nightly pg_dump, and DB_* variables from its app Secret.";
    };
  };

  output = {
    name,
    config,
    ...
  }: let
    cfg = config;
    labels."app.kubernetes.io/name" = name;
    pg = cfg.postgres;
    db = "${name}-db";
    fromDb = key: {
      secretKeyRef = {
        name = "${db}-app";
        inherit key;
      };
    };
    dumpClaim = claimName name "db-dump" dumpPath;
  in
    mkMerge (
      mapAttrsToList (vol: v: staticVolume (claimName name vol v.path) v.path v.size) cfg.volumes
      ++ [
        {
          deployments.${name}.spec = {
            replicas = 1;
            strategy.type = "Recreate";
            selector.matchLabels = labels;
            template = {
              metadata.labels = labels;
              spec = {
                inherit (cfg) hostUsers;
                securityContext =
                  {seccompProfile.type = "RuntimeDefault";}
                  // optionalAttrs (cfg.runAs != null) {
                    runAsUser = cfg.runAs.uid;
                    runAsGroup = cfg.runAs.gid;
                  }
                  // optionalAttrs (cfg.supplementalGroups != []) {inherit (cfg) supplementalGroups;};
                containers.${name} = {
                  inherit (cfg) image;
                  ports.http.containerPort = cfg.port;
                  env =
                    mapAttrs (_: value: {inherit value;}) cfg.env
                    // optionalAttrs (pg != null) {
                      DB_HOST.valueFrom = fromDb "host";
                      DB_USER.valueFrom = fromDb "username";
                      DB_PASSWORD.valueFrom = fromDb "password";
                      DB_NAME.valueFrom = fromDb "dbname";
                    };
                  envFrom = mkIf (cfg.envFrom != []) (map (s: {secretRef.name = s;}) cfg.envFrom);
                  volumeMounts = mapAttrs' (vol: v:
                    nameValuePair v.mountPath {
                      name = vol;
                      inherit (v) readOnly;
                    })
                  cfg.volumes;
                  resources = mkIf cfg.gpu {limits.${node.gpu.resource} = 1;};
                };
                volumes = mapAttrs (vol: v: {persistentVolumeClaim.claimName = claimName name vol v.path;}) cfg.volumes;
              };
            };
          };

          services.${name}.spec = {
            selector = labels;
            ports.http = {
              port = 80;
              targetPort = cfg.port;
            };
          };

          httpRoutes = mkIf (cfg.hostnames != []) {
            ${name}.spec = {
              parentRefs = [
                {
                  name = "edge";
                  namespace = "envoy-gateway-system";
                }
              ];
              inherit (cfg) hostnames;
              rules = [
                {
                  backendRefs = [
                    {
                      inherit name;
                      port = 80;
                    }
                  ];
                }
              ];
            };
          };
        }
        (mkIf (pg != null) (mkMerge [
          (staticVolume dumpClaim dumpPath "1Ti")
          {
            clusters.${db}.spec = {
              instances = 1;
              inherit (pg) imageName;
              storage = {
                storageClass = "local-path";
                size = "20Gi";
              };
              bootstrap.initdb =
                {
                  database = name;
                  owner = name;
                }
                // optionalAttrs (pg.extensions != []) {
                  postInitApplicationSQL = map (e: "CREATE EXTENSION IF NOT EXISTS ${e} CASCADE;") pg.extensions;
                };
              postgresql = mkIf (pg.sharedPreloadLibraries != []) {
                shared_preload_libraries = pg.sharedPreloadLibraries;
              };
              monitoring.enablePodMonitor = true;
            };

            cronJobs."${db}-dump".spec = {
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
                  image = pg.imageName;
                  command = [
                    "sh"
                    "-c"
                    ''pg_dump -Fc "$uri" > /backup/${name}.dump.tmp && mv /backup/${name}.dump.tmp /backup/${name}.dump''
                  ];
                  env.uri.valueFrom = fromDb "uri";
                  volumeMounts."/backup".name = "backup";
                };
                volumes.backup.persistentVolumeClaim.claimName = dumpClaim;
              };
            };
          }
        ]))
      ]
    );
}
