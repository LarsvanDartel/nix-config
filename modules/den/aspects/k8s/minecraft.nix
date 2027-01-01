# k8s.minecraft — the Create modpack server, started on connect by mc-router, on endeavour's k3s.
{den, ...}: let
  charts = import ./_nixidy/charts.nix;
  static = import ./_nixidy/static-volume.nix;

  gamePort = 25565;
  # Simple Voice Chat (in the create pack).
  voicePort = 24454;

  # The owner of the worlds on the host; pinned now that no NixOS module declares it.
  uid = 961;
  gid = 960;
  dataDir = "/tank/minecraft/create";
  backupDir = "/tank/minecraft/backups";

  # Whitelist UUIDs from world/players/data; the UUID is the identity, the name a mutable label.
  whitelist = {
    Svenie23 = "1fd240dc-faa7-4a34-a12b-5465dec604d1";
    DeProGamer2015 = "584d73d3-c9e5-4d75-9fba-9c35d41531e7";
    DutchRD = "7239bc30-af4e-482c-9434-7ce3005cb917";
    Netwerk2009 = "88392a55-9cbc-4311-9fe1-9945a16abf72";
    PittyPfert = "f2bfe527-e914-4d2b-b72b-3f1708452082";
  };

  data = static.mk "minecraft" "data" dataDir;
  backups = static.mk "minecraft" "backups" backupDir;

  # The chart names the StatefulSet and its Service `<release>-minecraft`.
  server = "create-minecraft";
in {
  den.aspects.k8s.minecraft = {
    includes = [den.aspects.services.k3s];

    # L4: a game client can't follow an IdP redirect; the whitelist is the access control.
    netbird-service = {host, ...}: let
      targets = port: [
        {
          peer = host.name;
          inherit port;
        }
      ];
    in {
      minecraft-create = {
        domain = "create.lvdar.nl";
        mode = "tcp";
        listenPort = gamePort;
        bearerAuth.enable = false;
        targets = targets gamePort;
      };

      # A broken voice port is silent while the game still works. L4 routes by listen port,
      # so the client's default (game address, this port) lands here.
      minecraft-create-voice = {
        domain = "create-voice.lvdar.nl";
        mode = "udp";
        listenPort = voicePort;
        bearerAuth.enable = false;
        targets = targets voicePort;
      };
    };

    nixos = {config, ...}: {
      cosmos.services.app-ingress.names."create.lvdar.nl" = {
        tcp.${toString gamePort} = "${config.cosmos.k8s.nodeAddress}:${toString gamePort}";
        udp.${toString voicePort} = "${config.cosmos.k8s.nodeAddress}:${toString voicePort}";
      };

      users = {
        users.minecraft = {
          isSystemUser = true;
          inherit uid;
          group = "minecraft";
        };
        groups.minecraft.gid = gid;
      };

      systemd = {
        tmpfiles.rules = ["d ${backupDir} 0770 minecraft minecraft -"];

        # A missing dataset would let the pod write the worlds onto the wiped root.
        services.k3s.unitConfig.RequiresMountsFor = ["/tank/minecraft"];
      };

      cosmos.k8s = {
        # The password mc-backup uses to pause saves over rcon.
        secrets.minecraft.minecraft-rcon.data.rcon-password = {
          key = "minecraft/rcon-password";
          generate = {
            rule = "hex";
            length = 24;
          };
        };

        isolation.minecraft = {
          mesh.tcp = [25565];
          mesh.udp = [24454];
          kubeApi = true;
          internet = true;
        };

        applications.minecraft = {lib, ...}: {
          # mc-router owns the replica count; Argo must not scale it back.
          ignoreDifferences.StatefulSet = {
            group = "apps";
            jqPathExpressions = [".spec.replicas"];
          };

          helm.releases = {
            create = {
              chart = lib.helm.downloadHelmChart charts.minecraft;
              values = {
                image = {
                  # NeoForge 1.21.1 runs on Java 21.
                  tag = "2026.12.0-java21";
                  pullPolicy = "IfNotPresent";
                };

                workloadAsStatefulSet = true;
                # mc-router owns the replica count (0 idle, 1 while players are on).
                autoscaled = true;
                # Room for the final backup after the server saves and stops.
                terminationGracePeriodSeconds = 300;

                # ~150 mods: the heap plus metaspace and off-heap; no limit, the JVM heap is the bound.
                resources.requests = {
                  memory = "11Gi";
                  cpu = "1";
                };

                # Installing the loader and ~150 mods outlasts the liveness probe's default window.
                startupProbe = {
                  enabled = true;
                  failureThreshold = 60;
                  periodSeconds = 10;
                };

                # The data's owner on the host; its group is already writable, so no fsGroup chown.
                podSecurityContext = {
                  runAsUser = uid;
                  runAsGroup = gid;
                  fsGroup = null;
                };

                persistence.dataDir = {
                  enabled = true;
                  existingClaim = data.claim;
                };

                minecraftServer = {
                  eula = "TRUE";
                  version = "1.21.1";
                  type = "NEOFORGE";
                  motd = "lvdar.nl — Create";
                  memory = "10G";
                  whitelist = builtins.concatStringsSep "," (builtins.attrValues whitelist);

                  rcon = {
                    enabled = true;
                    existingSecret = "minecraft-rcon";
                    secretKey = "rcon-password";
                  };

                  extraPorts = [
                    {
                      name = "voice";
                      containerPort = voicePort;
                      protocol = "UDP";
                      service = {
                        enabled = true;
                        embedded = false;
                        type = "NodePort";
                        port = voicePort;
                        nodePort = voicePort;
                        externalTrafficPolicy = "Local";
                        annotations = {};
                      };
                    }
                  ];
                };

                extraEnv = {
                  # Hand-synced with packs/create/pack.toml [versions] in the modpacks repo; bump both together.
                  NEOFORGE_VERSION = "21.1.259";
                  PACKWIZ_URL = "https://packs.lvdar.nl/create/pack.toml";
                  USE_AIKAR_FLAGS = "true";
                  # Kicks online players removed from the whitelist; without it the list only gates new joins.
                  ENFORCE_WHITELIST = "TRUE";
                };

                serviceAnnotations = {
                  "mc-router.itzg.me/externalServerName" = "create.lvdar.nl";
                  "mc-router.itzg.me/autoScaleUp" = "true";
                };

                mcbackup = {
                  enabled = true;
                  # Without it a session shorter than the interval is never backed up.
                  backupOnTerminate = true;
                  backupName = "create";
                  image = {
                    tag = "2026.12.3";
                    pullPolicy = "IfNotPresent";
                  };
                  persistence.backupDir = {
                    enabled = true;
                    existingClaim = backups.claim;
                  };
                };
              };
            };

            mc-router = {
              chart = lib.helm.downloadHelmChart charts.mcRouter;
              # The values schema $refs a URL the build sandbox can't fetch.
              extraOpts = ["--skip-schema-validation"];
              values = {
                image = {
                  tag = "1.57.4";
                  pullPolicy = "IfNotPresent";
                };

                podSecurityContext.seccompProfile.type = "RuntimeDefault";
                securityContext = {
                  runAsNonRoot = true;
                  runAsUser = 65534;
                  allowPrivilegeEscalation = false;
                  readOnlyRootFilesystem = true;
                  capabilities.drop = ["ALL"];
                };

                services = {
                  minecraft = {
                    type = "NodePort";
                    port = gamePort;
                    nodePort = gamePort;
                  };
                  # A mesh-borne NodePort needs Local, or NetBird's forward filter drops it.
                  extraServiceSpec.externalTrafficPolicy = "Local";
                };

                minecraftRouter.autoScale = {
                  up.enabled = true;
                  down = {
                    enabled = true;
                    after = "10m";
                  };
                };

                # A modded start outlasts the client's 30 s login timeout, so say so instead of hanging.
                extraEnv = {
                  AUTO_SCALE_WAKE_KICK_MESSAGE = "The server is starting. Rejoin in a few minutes.";
                  AUTO_SCALE_ASLEEP_MOTD = "Asleep: join to start the server.";
                };
              };
            };
          };

          resources = lib.mkMerge [
            data.resources
            backups.resources
            {
              statefulSets.${server}.spec.template.spec.hostUsers = false;
              deployments.mc-router.spec.template.spec.hostUsers = false;
            }
          ];
        };
      };
    };
  };
}
