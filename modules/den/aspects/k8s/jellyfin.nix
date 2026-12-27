# k8s.jellyfin — media server with hardware transcoding and login through kanidm (upstream chart), on endeavour's k3s.
{
  den,
  inputs,
  ...
}: let
  stage = "live";
  live = stage == "live";

  edge = import ./_edge.nix;
  media = import ../services/_media.nix;
  charts = import ./_nixidy/charts.nix;
  static = import ./_nixidy/static-volume.nix;
  node = import ./_nixidy/node.nix;

  domain =
    if live
    then "jellyfin.lvdar.nl"
    else edge.testDomain "jellyfin";

  # The owner of the data on the host; pinned once the NixOS service is gone.
  uid = 991;
  gid = 988;

  port = 8096;
  # The host's release or newer.
  version = "12.4";

  # The database (image paths under metadata/) and system.xml hold these absolute paths, so the pod keeps them.
  stateDir = "/var/lib/jellyfin";
  cacheDir = "/var/cache/jellyfin";
  libraryDir = "${media.root}/library";
  hostStateDir = "/persist/var/lib/jellyfin";
  backupDir = "/persist/var/backup/jellyfin";

  # Where the device plugin mounts the render node: the only one the pod sees.
  renderNode = "/dev/dri/renderD128";

  state = static.mk "jellyfin" "state" (
    if live
    then hostStateDir
    else "/tank/k8s-test/jellyfin/config"
  );
  library = static.mk "jellyfin" "library" libraryDir;
in {
  # The tack patch adds the Authorization header: EnableLegacyAuthorization=false ignores X-Emby-Token alone (a silent 401).
  tack.inputs.jellarr = {
    url = "github:venkyr77/jellarr";
    patches = ["patches/jellarr/authorization-header.patch"];
    group = "services";
  };

  # Pins jellarr's pnpmDeps hash, which shifts with pnpm's store format; warns once upstream changes it.
  # To regenerate: set the replacement hash to "", build jellarr, copy "got:".
  nixpkgs.overlays = [
    (final: prev: {
      fetchPnpmDeps = args:
        prev.fetchPnpmDeps (
          if args.pname or null != "jellarr"
          then args
          else if args.hash == "sha256-jo1BjRAjjfNKF0xb5cLCuELSveHeJ98iLPhMDKP1QbI="
          then args // {hash = "sha256-7VXyltKa602y4vdmLYyLHFYbcwc8DKQ/dMzEKOYPHT0=";}
          else
            prev.lib.warn ''
              modules/den/aspects/k8s/jellyfin.nix: jellarr's pnpmDeps hash changed upstream; delete the fetchPnpmDeps override.
            ''
            args
        );
    })
  ];

  den.aspects.k8s.jellyfin = {
    includes = [
      den.aspects.services.k3s
      den.aspects.services.media
    ];

    netbird-service = {host, ...}: {
      jellyfin = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    kanidm-provision = {
      groups = {
        jellyfin-users = {
          overwriteMembers = false;
          members = ["lvdar"];
        };
        jellyfin-movies = {
          overwriteMembers = false;
          members = ["lvdar"];
        };
        jellyfin-admin.members = ["lvdar"];
      };
      oauth2.jellyfin = {
        displayName = "Jellyfin";
        basicSecret = "jellyfin/oauth-client-secret";
        originUrl = ["https://${domain}/sso/OID/redirect/kanidm"];
        originLanding = "https://${domain}";
        scopeMaps.jellyfin-users = ["openid" "profile" "email"];
        supplementaryScopeMaps.jellyfin-users = ["jellyfin_groups"];
        claimMaps.jellyfin_groups = {
          joinType = "array";
          valuesByGroup = {
            jellyfin-users = ["jellyfin"];
            jellyfin-admin = ["jellyfin_admin"];
            jellyfin-movies = ["jellyfin_movies"];
          };
        };
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      # Host pkgs, for the fetchPnpmDeps override above.
      jellarr = pkgs.callPackage "${inputs.jellarr}/nix/package.nix" {};
    in {
      imports = [inputs.jellarr.nixosModules.default];

      cosmos.k8s.applications.jellyfin = {lib, ...}: {
        helm.releases.jellyfin = {
          chart = lib.helm.downloadHelmChart charts.jellyfin;
          values = {
            image.tag = version;
            deploymentStrategy.type = "Recreate";

            # No hostUsers in the chart's pod: it keeps the host's user namespace, which the render node and the owner's uid need.
            podSecurityContext = {
              runAsUser = uid;
              runAsGroup = gid;
              supplementalGroups = [media.gid];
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
                # The host's jellyfin could only read it either.
                name = "library";
                mountPath = libraryDir;
                readOnly = true;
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
            # Service links inject JELLYFIN_PORT=tcp://…, and jellyfin reads JELLYFIN_* variables as configuration; the chart has no value for it.
            deployments.jellyfin.spec.template.spec.enableServiceLinks = false;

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

            # The old port over the mesh and the LAN: jellarr on the host, and the TVs.
            services.jellyfin-host.spec = {
              type = "NodePort";
              externalTrafficPolicy = "Local";
              selector."app.kubernetes.io/name" = "jellyfin";
              ports.http = {
                inherit port;
                targetPort = port;
                nodePort = port;
              };
            };
          }
        ];
      };

      sops = {
        secrets = {
          "jellyfin/api-key" = {};
          "jellyfin/lvdar-password".owner = "jellarr";
        };

        templates.jellarr-env = {
          content = ''
            JELLARR_API_KEY=${config.sops.placeholder."jellyfin/api-key"}
          '';
          owner = "jellarr";
        };
      };

      users = lib.mkIf live {
        users.jellyfin = {
          isSystemUser = true;
          inherit uid;
          group = "jellyfin";
        };
        groups.jellyfin.gid = gid;
      };

      systemd.tmpfiles.rules = lib.mkIf live [
        "d ${hostStateDir} 0700 jellyfin jellyfin -"
        "d ${backupDir} 0700 jellyfin jellyfin -"
      ];

      # Not metadata/: jellyfin downloads it again. restic.nix excludes the live database; backupDir has a consistent copy.
      cosmos.services.restic.paths =
        lib.mkIf live (map (d: "${hostStateDir}/${d}") ["config" "data" "plugins" "root"] ++ [backupDir]);

      systemd.services.jellyfin-backup = lib.mkIf live {
        description = "sqlite backup of jellyfin's database";
        # Before restic at 02:00.
        startAt = "01:45";
        serviceConfig = {
          Type = "oneshot";
          User = "jellyfin";
          Group = "jellyfin";
          UMask = "0077";
        };
        script = ''
          ${lib.getExe pkgs.sqlite} ${hostStateDir}/data/jellyfin.db ".backup '${backupDir}/jellyfin.db'"
        '';
      };

      # Password logins reach jellyfin from the proxy, past nginx; jellyfin-bf bans brute force at the edge.
      # Loki, not the log files: they are 0600 and crowdsec is a DynamicUser that no ACL can name at boot.
      services.crowdsec = lib.mkIf config.services.crowdsec.enable {
        hub.collections = ["LePresidente/jellyfin"];
        settings.acquisitions = [
          {
            source = "loki";
            url = "http://127.0.0.1:${toString config.cosmos.services.loki.port}";
            query = ''{namespace="jellyfin",container="jellyfin"}'';
            wait_for_ready = "120s";
            labels.type = "jellyfin";
          }
        ];
      };
      systemd.services.crowdsec = lib.mkIf config.services.crowdsec.enable {
        after = ["loki.service"];
        wants = ["loki.service"];
      };

      # No bootstrap: it stops the host's jellyfin.service and writes its database; the key is already in the migrated one.
      services.jellarr = {
        enable = true;
        environmentFile = config.sops.templates.jellarr-env.path;

        config = {
          version = 1;
          base_url = "http://${config.cosmos.k8s.nodeAddress}:${toString port}";

          encoding = {
            enableHardwareEncoding = true;
            hardwareAccelerationType = "vaapi";
            vaapiDevice = renderNode;
            enableDecodingColorDepth10Hevc = true;
            allowHevcEncoding = true;
            allowAv1Encoding = true;
            hardwareDecodingCodecs = ["h264" "hevc" "mpeg2video" "vc1" "vp9" "av1"];
          };

          library.virtualFolders = [
            {
              name = "Movies";
              collectionType = "movies";
              libraryOptions.pathInfos = [{path = "${libraryDir}/movies";}];
            }
            {
              name = "Shows";
              collectionType = "tvshows";
              libraryOptions.pathInfos = [{path = "${libraryDir}/shows";}];
            }
            {
              # No online metadata to scrape.
              name = "Lectures";
              collectionType = "homevideos";
              libraryOptions.pathInfos = [{path = "${libraryDir}/lectures";}];
            }
            {
              name = "Anime";
              collectionType = "tvshows";
              libraryOptions.pathInfos = [{path = "${libraryDir}/anime";}];
            }
          ];

          users = [
            {
              name = "lvdar@lvdar.nl";
              passwordFile = config.sops.secrets."jellyfin/lvdar-password".path;
              policy.isAdministrator = true;
            }
          ];

          branding = {
            loginDisclaimer = ''
              <form action="https://${domain}/sso/OID/start/kanidm">
                <button class="raised block emby-button button-submit">
                  Sign in with SSO
                </button>
              </form>
            '';
            customCss = ''
              a.raised.emby-button {
                padding: 0.9em 1em;
                color: inherit !important;
              }

              .disclaimerContainer {
                display: block;
              }
            '';
          };

          system = {
            trickplayOptions = {
              enableHwAcceleration = true;
              enableHwEncoding = true;
            };
            pluginRepositories = [
              {
                name = "Jellyfin Stable";
                url = "https://repo.jellyfin.org/files/plugin/manifest.json";
                enabled = true;
              }
              {
                name = "Jellyfin SSO Plugin";
                url = "https://raw.githubusercontent.com/9p4/jellyfin-plugin-sso/manifest-release/manifest.json";
                enabled = true;
              }
              {
                name = "Intro Skipper";
                url = "https://intro-skipper.org/manifest.json";
                enabled = true;
              }
            ];
          };
        };
      };

      # jellarr's module has no package option.
      systemd.services.jellarr.serviceConfig.ExecStart = lib.mkForce (lib.getExe jellarr);
    };
  };
}
