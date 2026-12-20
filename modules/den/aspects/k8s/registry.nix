# k8s.registry — the zot image registry on endeavour's k3s: config-built images from the seed unit, app images pushed by their repositories' spindle CI.
{den, ...}: let
  static = import ./_nixidy/static-volume.nix;
  edge = import ./_edge.nix;

  port = 5000;
  # Not 5000: kavita listens there on the host, and a NodePort on the same address would shadow it.
  nodePort = 5500;
  # The owner of /tank/registry; nothing else on the host uses it.
  uid = 945;
  dataDir = "/tank/registry";
  data = static.mk "registry" "data" dataDir;
  domain = "registry.lvdar.nl";

  labels."app.kubernetes.io/name" = "registry";

  # Who may push each CI-built image: the repository DID in the spindle's OIDC token.
  publishers = {
    gewis-aoc = "did:plc:aomkxcjtprbtc6rzsho5rexe";
    minecraft-packs = "did:plc:lz6wnhglzbatsbxadexhf3bx";
    site = "did:plc:bg5zheycdntqjciim7utj4p2";
    tile-traccar = "did:plc:becwtf6zuchk6brq4ffzelxc";
    typstnique = "did:plc:6a3m23qfarmtw43jgrzvwbcy";
  };
  reader = {
    users = ["reader"];
    actions = ["read"];
  };

  # Nothing anonymous: containerd reads as reader, the seed unit pushes as pusher, CI as its repository's DID.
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
      # zot's 60 s default cuts large layer uploads through the edge.
      readTimeout = "0s";
      writeTimeout = "0s";
      auth = {
        htpasswd.path = "/auth/htpasswd";
        failDelay = 5;
        # No realm/service: zot would challenge with Bearer, whose token endpoint refuses htpasswd users.
        bearer.oidc = [
          {
            issuer = "https://spindle.lvdar.nl";
            audiences = ["https://${domain}"];
            claimMapping = {
              validations = [
                {
                  expression = "claims.ref == 'refs/heads/main'";
                  message = "only main may publish";
                }
              ];
              username = "claims.repository";
            };
          }
        ];
      };
      accessControl.repositories =
        {
          "**" = {
            policies = [
              {
                users = ["pusher"];
                actions = ["read" "create" "update" "delete"];
              }
              reader
            ];
            defaultPolicy = [];
          };
        }
        // builtins.mapAttrs (_: did: {
          # pusher stays on the per-image entries: they replace "**" for their repository.
          policies = [
            reader
            {
              users = ["pusher"];
              actions = ["read" "create" "update" "delete"];
            }
            {
              users = [did];
              actions = ["read" "create" "update"];
            }
          ];
          defaultPolicy = [];
        })
        publishers;
    };
    log.level = "info";
  };
in {
  den.aspects.k8s.registry = {
    includes = [den.aspects.services.k3s];

    # Ungated: zot's own auth decides who reads or pushes.
    netbird-service = {host, ...}: {
      registry = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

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
        registry.publishers = publishers;

        secrets.registry.registry.data.htpasswd = {
          key = "registry/htpasswd-b64";
          generate = {
            rule = "script";
            script = ''
              {
                htpasswd -nbB pusher "$(cat "$deps/registry__pusher-password")"
                htpasswd -nbB reader "$(cat "$deps/registry__reader-password")"
              } | grep -v '^$' | base64 -w0
            '';
            dependencies = ["registry/pusher-password" "registry/reader-password"];
          };
          base64 = true;
        };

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
                  metadata = {
                    inherit labels;
                    # A config change restarts zot: the ConfigMap alone does not.
                    annotations."checksum/config" = builtins.hashString "sha256" (builtins.toJSON zotConfig);
                  };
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

              # The node's mesh/LAN address, for containerd and the seed unit; the public name goes through the edge.
              services.registry.spec = {
                type = "NodePort";
                externalTrafficPolicy = "Local";
                selector = labels;
                ports.http = {
                  inherit port nodePort;
                  targetPort = port;
                };
              };

              # Envoy's default 15 s route timeout would cut layer uploads.
              httpRoutes.registry.spec = {
                parentRefs = [edge.parentRef];
                hostnames = [domain];
                rules = [
                  {
                    backendRefs = [
                      {
                        name = "registry";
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
    };
  };
}
