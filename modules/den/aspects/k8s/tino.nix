# k8s.tino — TINO (github:confirm/tino), a git+Typst collaborative editor, with the GEWIS minutes watcher, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;
  static = import ./_nixidy/static-volume.nix;

  port = 3040;
  domain = "tino.lvdar.nl";

  # The owner of the data on the host; pinned now that no NixOS module declares it.
  uid = 950;
  gid = 949;
  dataDir = "/persist/var/lib/tino";
  stateDir = "/persist/var/lib/gewis-minutes-watcher";

  # The watcher's volumes; its data claim is the webApp's own (same name, vol and path).
  data = static.mk "tino" "data" dataDir;
  state = static.mk "gewis-minutes-watcher" "state" stateDir;

  watcherLabels."app.kubernetes.io/name" = "gewis-minutes-watcher";
in {
  den.aspects.k8s.tino = {
    includes = [den.aspects.services.k3s];

    netbird-service = {host, ...}: {
      tino = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    kanidm-provision = {
      groups = {
        tino-users = {
          overwriteMembers = false;
          members = ["lvdar"];
        };
        tino-admin.members = ["lvdar"];
      };
      oauth2.tino = {
        displayName = "TINO";
        originUrl = ["https://${domain}/oidc/callback"];
        originLanding = "https://${domain}";
        basicSecret = "tino/oauth-client-secret";
        # TINO sends no PKCE challenge; kanidm enforces it otherwise.
        allowInsecureClientDisablePkce = true;
        # TINO hardcodes the "groups" scope; kanidm refuses ungranted
        # scopes. The resulting raw claim is simply unused.
        scopeMaps.tino-users = ["openid" "profile" "email" "groups"];
        # TINO bucket ACLs match against these values, so a kanidm group
        # must be listed here before an ACL can reference it.
        claimMaps.tino_groups = {
          joinType = "array";
          valuesByGroup = {
            tino-admin = ["admins"];
            tino-users = ["tino-users"];
          };
        };
      };
    };

    nixos = {
      config,
      pkgs,
      ...
    }: let
      pythonEnv = pkgs.python3.withPackages (ps: [ps.tino]);

      # Replaces upstream's `git lfs install --system`: the image has no
      # writable system gitconfig, so it goes in via GIT_CONFIG_SYSTEM.
      gitConfig = pkgs.writeTextDir "etc/tino-gitconfig" ''
        [core]
            attributesFile = ${pkgs.python3Packages.tino}/share/tino/gitattributes
        [filter "lfs"]
            clean = git-lfs clean -- %f
            smudge = git-lfs smudge -- %f
            process = git-lfs filter-process
            required = true
      '';

      # The pods run as the host owner of the data, which git wants in passwd.
      nss = pkgs.dockerTools.fakeNss.override {
        extraPasswdLines = ["tino:x:${toString uid}:${toString gid}:tino:/var/lib/tino:/bin/sh"];
        extraGroupLines = ["tino:x:${toString gid}:"];
      };

      watcher = pkgs.writers.writePython3Bin "gewis-minutes-watcher" {} (
        builtins.readFile ../services/_gewis/minutes-watcher.py
      );
    in {
      users = {
        users.tino = {
          isSystemUser = true;
          inherit uid;
          group = "tino";
          home = "/var/lib/tino";
        };
        groups.tino.gid = gid;
      };

      systemd.tmpfiles.rules = [
        "d ${dataDir} 0750 ${toString uid} ${toString gid} - -"
        # TINO only reads fonts from TINO_FONT_DIR (user-uploadable), so seed
        # it with `C` (copy once if absent). Lato Black is the GEWIS wordmark.
        "C ${dataDir}/fonts/lato - ${toString uid} ${toString gid} - ${pkgs.lato}/share/fonts"
        "d ${stateDir} 0750 ${toString uid} ${toString gid} - -"
      ];

      cosmos.k8s = {
        images.tino = pkgs.dockerTools.streamLayeredImage {
          name = "tino";
          contents = [pythonEnv pkgs.gitMinimal pkgs.git-lfs pkgs.typst pkgs.cacert gitConfig nss];
          extraCommands = "mkdir -m 1777 tmp";
          config = {
            Entrypoint = ["gunicorn" "-k" "uvicorn.workers.UvicornWorker" "-w" "1" "-b" "0.0.0.0:${toString port}" "--worker-tmp-dir" "/tmp" "--chdir" "/tmp" "tino:create_app()"];
            Env = ["PATH=/bin" "SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"];
            ExposedPorts."${toString port}/tcp" = {};
          };
        };

        images.gewis-minutes-watcher = pkgs.dockerTools.streamLayeredImage {
          name = "gewis-minutes-watcher";
          contents = [pkgs.python3 pkgs.typst pkgs.gitMinimal pkgs.cacert watcher nss];
          extraCommands = "mkdir -m 1777 tmp";
          config = {
            Entrypoint = ["gewis-minutes-watcher"];
            Env = ["PATH=/bin" "SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"];
          };
        };

        # Unset, TINO picks a random key per process, so every gunicorn worker
        # respawn silently invalidates all sessions (login loops).
        secrets.tino.tino.data = {
          TINO_OIDC_CLIENT_SECRET = {
            key = "tino/oauth-client-secret";
          };
          TINO_SECRET_KEY = {
            key = "tino/session-secret-key";
            generate = {
              rule = "hex";
              length = 32;
            };
          };
        };

        # Mint via TINO's UI with *editor* access only (docs/src/notes/gewis-minutes-watcher.md#writes);
        # add each new committee bucket to the key's access map.
        secrets.tino.watcher.data.TINO_API_KEY.key = "gewis-minutes-watcher/tino-api-key";

        isolation.tino = {
          edge = [port];
          internet = true;
        };

        applications.tino = {lib, ...}: {
          templates.webApp.tino = {
            image = config.cosmos.k8s.imageRefs.tino;
            inherit port;
            hostnames = [domain];
            runAs = {inherit uid gid;};
            envFrom = ["tino"];
            volumes.data = {
              path = dataDir;
              mountPath = "/var/lib/tino";
            };
            env = {
              TINO_DATA_DIR = "/var/lib/tino";
              TINO_BASE_URL = "https://${domain}";
              TINO_OIDC_DISCOVERY_URL = "https://auth.lvdar.nl/oauth2/openid/tino/.well-known/openid-configuration";
              TINO_OIDC_CLIENT_ID = "tino";
              # Not "groups": that claim is fleet-wide and pushes TINO's userinfo cookie past the ~4KB
              # browser cap, so logins never stick.
              TINO_OIDC_GROUPS_CLAIM = "tino_groups";
              TINO_ACCENT_COLOUR = "red";
              GIT_CONFIG_SYSTEM = "${gitConfig}/etc/tino-gitconfig";
              HOME = "/var/lib/tino";
              XDG_CACHE_HOME = "/var/lib/tino/.cache";
            };
          };

          resources = lib.mkMerge [
            state.resources
            {
              deployments.tino.spec.template.spec.priorityClassName = "critical-apps";

              deployments.gewis-minutes-watcher.spec = {
                replicas = 1;
                strategy.type = "Recreate";
                selector.matchLabels = watcherLabels;
                template = {
                  metadata.labels = watcherLabels;
                  spec = {
                    hostUsers = false;
                    enableServiceLinks = false;
                    securityContext = {
                      seccompProfile.type = "RuntimeDefault";
                      runAsUser = uid;
                      runAsGroup = gid;
                    };
                    containers.gewis-minutes-watcher = {
                      image = config.cosmos.k8s.imageRefs.gewis-minutes-watcher;
                      envFrom = [{secretRef.name = "watcher";}];
                      env = {
                        TINO_BUCKET_DIR.value = "/var/lib/tino/buckets";
                        WATCHER_STATE_FILE.value = "/var/lib/gewis-minutes-watcher/state.json";
                        WATCHER_POLL_SECONDS.value = "60";
                        TINO_URL.value = "http://tino.tino.svc";
                        HOME.value = "/tmp";
                      };
                      volumeMounts = {
                        "/var/lib/tino".name = "data";
                        "/var/lib/gewis-minutes-watcher".name = "state";
                      };
                    };
                    volumes = {
                      data.persistentVolumeClaim.claimName = data.claim;
                      state.persistentVolumeClaim.claimName = state.claim;
                    };
                  };
                };
              };
            }
          ];
        };
      };
    };
  };
}
