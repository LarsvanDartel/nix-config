# k8s.soularr — searches Soulseek through slskd for what Lidarr is missing, and rescues releases Lidarr cannot parse.
{
  den,
  lib,
  ...
}: let
  static = import ./_nixidy/static-volume.nix;
  media = import ../services/_media.nix;
  soulseek = import ./_soulseek.nix;
  stateDir = "${media.arrStateDir}/soularr";

  # `$NAME` is expanded from the environment by Soularr.
  settings = lib.generators.toINI {} {
    Lidarr = {
      api_key = "$LIDARR_API_KEY";
      host_url = "http://lidarr.lidarr.svc";
      download_dir = soulseek.downloads;
      disable_sync = "False";
    };
    Slskd = {
      api_key = "$SLSKD_API_KEY";
      host_url = "http://slskd.downloads.svc:${toString soulseek.port}";
      download_dir = soulseek.downloads;
      delete_searches = "True";
      stalled_timeout = 3600;
      remote_queue_timeout = 1800;
    };
    "Release Settings" = {
      use_most_common_tracknum = "True";
      allow_multi_disc = "True";
      skip_region_check = "True";
      accepted_formats = "CD,Digital Media,Vinyl";
    };
    "Search Settings" = {
      search_timeout = 5000;
      maximum_peer_queue = 50;
      minimum_filename_match_ratio = 0.8;
      # Lidarr's "FLAC or 320" profile rejects anything else at import.
      allowed_filetypes = "flac,mp3 320";
      search_type = "incrementing_page";
      search_source = "missing";
      number_of_albums_to_grab = 10;
      # Single titles alone ("Love") match everyone's files.
      album_prepend_artist = "True";
      search_retry_wait_hours = 168;
      failed_import_denylist = "True";
      ignore_failed_users = "True";
    };
    "Download Settings".download_filtering = "True";
    Logging = {
      level = "INFO";
      log_to_file = "False";
    };
  };

  state = static.mk "soularr" "data" stateDir;
  downloads = static.mk "soularr" "soulseek" soulseek.root;
in {
  den.aspects.k8s.soularr = {
    includes = [
      den.aspects.services.k3s
      den.aspects.services.media
    ];

    nixos = {
      cosmos.k8s = {
        secrets.soularr.soularr.data = {
          LIDARR_API_KEY.key = "lidarr/api-key";
          SLSKD_API_KEY.key = "slskd/api-key";
        };

        isolation.soularr.to = {
          downloads = [soulseek.port];
          lidarr = [8686];
        };

        applications.soularr.resources = lib.mkMerge [
          state.resources
          downloads.resources
          {
            configMaps.soularr.data = {
              "config.ini" = settings;
              "rescue.py" = builtins.readFile ./_soularr/rescue.py;
            };

            cronJobs.lidarr-rescue.spec = {
              schedule = "30 4 * * *";
              concurrencyPolicy = "Forbid";
              jobTemplate.spec = {
                # One release search per missing album takes a while; the next night retries.
                activeDeadlineSeconds = 7200;
                backoffLimit = 0;
                template.spec = {
                  restartPolicy = "Never";
                  hostUsers = false;
                  enableServiceLinks = false;
                  securityContext = {
                    runAsUser = soulseek.uid;
                    runAsGroup = media.gid;
                    seccompProfile.type = "RuntimeDefault";
                  };
                  containers.rescue = {
                    image = "mrusse08/soularr:v1.2.4";
                    args = ["python3" "-u" "/config/rescue.py"];
                    env.LIDARR_API_KEY.valueFrom.secretKeyRef = {
                      name = "soularr";
                      key = "LIDARR_API_KEY";
                    };
                    volumeMounts."/config" = {
                      name = "config";
                      readOnly = true;
                    };
                  };
                  volumes.config.configMap.name = "soularr";
                };
              };
            };

            deployments.soularr.spec = {
              replicas = 1;
              strategy.type = "Recreate";
              selector.matchLabels."app.kubernetes.io/name" = "soularr";
              template = {
                metadata.labels."app.kubernetes.io/name" = "soularr";
                metadata.annotations."checksum/config" = builtins.hashString "sha256" settings;
                spec = {
                  hostUsers = false;
                  enableServiceLinks = false;
                  securityContext = {
                    runAsUser = soulseek.uid;
                    runAsGroup = media.gid;
                    seccompProfile.type = "RuntimeDefault";
                  };
                  containers.soularr = {
                    image = "mrusse08/soularr:v1.2.4";
                    # Group-writable, so lidarr can move the tracks out of the folders Soularr makes.
                    args = ["/bin/sh" "-c" "umask 0002 && exec /app/run.sh --config-dir /config"];
                    env = {
                      WEBUI_ENABLED.value = "false";
                      SCRIPT_INTERVAL.value = "600";
                    };
                    envFrom = [{secretRef.name = "soularr";}];
                    volumeMounts = {
                      "/config" = {
                        name = "config";
                        readOnly = true;
                      };
                      "/data".name = "data";
                      # Same path as in slskd and lidarr: Soularr hands Lidarr absolute paths.
                      ${soulseek.root}.name = "soulseek";
                    };
                  };
                  volumes = {
                    config.configMap.name = "soularr";
                    data.persistentVolumeClaim.claimName = state.claim;
                    soulseek.persistentVolumeClaim.claimName = downloads.claim;
                  };
                };
              };
            };
          }
        ];
      };

      systemd.tmpfiles.rules = ["d ${stateDir} 0750 ${toString soulseek.uid} ${toString media.gid} - -"];
    };
  };
}
