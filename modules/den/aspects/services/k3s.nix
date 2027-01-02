# services.k3s — single-node k3s on endeavour; Argo CD syncs manifests/prod from main.
{
  den,
  inputs,
  ...
}: let
  inherit (import ../core/_networks.nix {inherit inputs;}) homePrefix6 ownAddress6 podPrefix4 podPrefix6 servicePrefix4 servicePrefix6;
  target = import ../k8s/_nixidy/target.nix;
  edge = import ../k8s/_edge.nix;
  argoUrl = "https://argocd.lvdar.nl";
  serverDir = "/var/lib/rancher/k3s/server";
  backupDir = "/persist/var/backup/k3s";
in {
  den.aspects.services.k3s = {
    includes = with den.aspects.services; [app-ingress own-network];
    kanidm-provision = {
      # One client for the mesh-only apps without a login; each aspect adds its own callback.
      groups.mesh-users = {
        overwriteMembers = false;
        members = ["lvdar"];
      };
      oauth2.mesh-apps = {
        displayName = "Mesh apps";
        basicSecret = "mesh-apps/oauth-client-secret";
        originLanding = "https://auth.lvdar.nl";
        preferShortUsername = true;
        scopeMaps.mesh-users = ["openid" "profile" "email"];
      };

      groups.argocd-admins = {
        overwriteMembers = false;
        members = ["lvdar"];
      };
      # Public client: Argo's UI does the code exchange with PKCE, so there is no secret.
      oauth2.argocd = {
        displayName = "Argo CD";
        public = true;
        originUrl = ["${argoUrl}/auth/callback"];
        originLanding = argoUrl;
        preferShortUsername = true;
        scopeMaps.argocd-admins = ["openid" "profile" "email" "argocd_roles"];
        claimMaps.argocd_roles.valuesByGroup.argocd-admins = ["admin"];
      };

      groups.kubernetes-admins = {
        overwriteMembers = false;
        members = ["lvdar"];
      };
      # Public client for kubelogin, which listens on these two addresses by default.
      oauth2.kubernetes = {
        displayName = "Kubernetes";
        public = true;
        originUrl = ["http://localhost:8000" "http://localhost:18000"];
        originLanding = argoUrl;
        preferShortUsername = true;
        scopeMaps.kubernetes-admins = ["openid" "profile" "email" "kubernetes_groups"];
        claimMaps.kubernetes_groups.valuesByGroup.kubernetes-admins = ["cluster-admin"];
      };
    };

    mesh-dns-record = edge.meshDns ["argocd.lvdar.nl"];

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.attrsets) mapAttrs;
      inherit (lib.types) attrsOf bool deferredModule either enum functionTo lines listOf nullOr package port str submodule;

      cfg = config.cosmos.k8s;
      commonSecrets = config.cosmos.security.sops.commonFile;

      registryAddress = "${cfg.nodeAddress}:5500";

      # Placeholders name files relative to nix-secrets, so the nixidy side decrypts them from its own root.
      relSops = path: lib.removePrefix (config.cosmos.security.sops.root + "/") path;
      sopsFiles = {
        common = commonSecrets;
        host = config.sops.defaultSopsFile;
      };

      secretType = submodule {
        options = {
          type = mkOption {
            type = str;
            default = "Opaque";
          };
          data = mkOption {
            type = attrsOf (submodule {
              options = {
                key = mkOption {
                  type = nullOr str;
                  default = null;
                  description = "The sops key holding the value.";
                };
                template = mkOption {
                  type = nullOr str;
                  default = null;
                  description = "The value as a string with cosmos.k8s.sopsRef placeholders, for a sops value embedded in a larger file.";
                };
                file = mkOption {
                  type = enum ["host" "common"];
                  default = "host";
                  description = "The host's own secrets file or hosts/common.";
                };
                generate = import ../core/_sops-generate.nix {inherit lib;};
                base64 = mkOption {
                  type = bool;
                  default = false;
                  description = "The sops value is already base64: it goes under the Secret's data, not stringData, so multi-line values survive the JSON template.";
                };
              };
            });
            description = "Secret keys, each from one sops key.";
          };
        };
      };

      portsOption = description:
        mkOption {
          type = listOf port;
          default = [];
          inherit description;
        };
      flagOption = description:
        mkOption {
          type = bool;
          default = false;
          inherit description;
        };
      # Ports are container ports, not a Service's.
      isolationType = submodule ({name, ...}: {
        options = {
          namespace = mkOption {
            type = str;
            default = name;
          };
          edge = portsOption "Ports Envoy may reach.";
          mesh.tcp = portsOption "TCP ports behind a NodePort, open to the mesh and the home LAN.";
          mesh.udp = portsOption "The same for UDP.";
          overlay.tcp = portsOption "TCP ports behind a NodePort, open to the mesh but not the LAN.";
          scrape = portsOption "Metrics ports Alloy may reach.";
          postgres = flagOption "The namespace has a CNPG cluster: Alloy and the operator may reach it, and it may reach the API server.";
          to = mkOption {
            type = attrsOf (listOf port);
            default = {};
            description = "Destination namespace → its ports. The destination's own policy opens them for this namespace.";
          };
          internet = flagOption "Any public address; never the mesh, the LAN or the host.";
          internetIPv6 = mkOption {
            type = bool;
            default = true;
            description = "Whether `internet` includes IPv6.";
          };
          gaia = flagOption "HTTPS of the fleet's own public names, kanidm included. Implied by `internet`.";
          mail = flagOption "The mail relay on gaia, over the mesh.";
          mdns6 = flagOption "mDNS over IPv6 on the pod network, where nobody answers: for an app that sends it on every interface and would otherwise count as blocked.";
          kubeApi = flagOption "The Kubernetes API server.";
          cluster = flagOption "Every pod on every port; for controllers.";
          host = portsOption "Ports on endeavour itself.";
          lan = mkOption {
            type = attrsOf (listOf port);
            default = {};
            description = "Address on the home LAN → its ports.";
          };
        };
      });
    in {
      options.cosmos.k8s = {
        applications = mkOption {
          type = attrsOf deferredModule;
          default = {};
          description = "nixidy application modules, rendered into manifests/prod by `nixidy switch .#prod`.";
        };

        secrets = mkOption {
          type = attrsOf (attrsOf secretType);
          default = {};
          description = "Kubernetes Secrets by namespace and name, rendered as SopsSecrets in the application of the same name.";
        };

        isolation = mkOption {
          type = attrsOf isolationType;
          default = {};
          description = "Which traffic may cross a namespace's boundary, by application name; everything else is denied. Rendered as a CiliumNetworkPolicy in that application. A connection between apps is declared on the client, in `to`.";
        };

        tls = mkOption {
          type = attrsOf (attrsOf (submodule ({name, ...}: {
            options = {
              upstreams = mkOption {
                type = attrsOf (either port str);
                description = "Hostname → the port the pod serves it on, or \"service:port\" to gate another pod from one of its own; the certificate names exactly these.";
              };
              selector = mkOption {
                type = attrsOf str;
                default."app.kubernetes.io/name" = name;
                description = "The pods' labels.";
              };
              exposure = mkOption {
                type = enum ["public" "mesh"];
                default = "public";
                description = "public: reached through gaia. mesh: only over the mesh, on endeavour's :443.";
              };
              login = mkOption {
                type = nullOr (either (enum ["own"]) (submodule {
                  options = {
                    clientID = mkOption {type = str;};
                    secret = mkOption {
                      type = str;
                      description = "The Secret holding client-secret and cookie-secret.";
                    };
                    skipRoutes = mkOption {
                      type = listOf str;
                      default = [];
                      description = "`METHOD=regex` routes open without a login.";
                    };
                  };
                }));
                default = null;
                description = "A kanidm login in front of the app; \"own\" for an app that has its own.";
              };
              locations = mkOption {
                type = lines;
                default = "";
                description = "More nginx `location` blocks for the sidecar's servers.";
              };
            };
          })));
          default = {};
          description = "TLS ended in the app's pod, by application and deployment name: a sidecar, certificate and TLSRoute.";
        };

        sopsRef = mkOption {
          type = functionTo str;
          readOnly = true;
          default = {
            key,
            file ? "host",
          }: "<<sops:${relSops sopsFiles.${file}}:${key}>>";
          description = "A placeholder for a sops value inside a secret template; the SopsSecret render substitutes it.";
        };

        manifestDir = mkOption {
          type = str;
          readOnly = true;
          default = "${serverDir}/manifests";
          description = "k3s's auto-deploy directory, where sops-nix renders the Secret manifests.";
        };

        nodeAddress = mkOption {
          type = str;
          description = "The node's mesh address: helper NodePorts and the host services pods push to.";
        };

        lanAddress = mkOption {
          type = str;
          default = "192.168.2.101";
          description = "The node's LAN address, reserved in the KPN Box: where pods reach endeavour. Cilium does not know the mesh address as the host.";
        };

        registry.host = mkOption {
          type = str;
          default = "registry.k3s.internal:5500";
          description = "The image host in manifests. It need not resolve: containerd's mirror points it at the registry on the node.";
        };

        registry.publishers = mkOption {
          type = attrsOf str;
          default = {};
          description = "Image name → DID of the knot repository whose spindle CI may push it; set by k8s.registry.";
        };

        images = mkOption {
          type = attrsOf package;
          default = {};
          description = "pkgs.dockerTools.streamLayeredImage images, pushed to the registry on every activation.";
        };

        ciImages = mkOption {
          type = attrsOf str;
          default = {};
          description = "Images their own repository's CI pushes, by name; the value is the tag, the pinned commit.";
        };

        imageRefs = mkOption {
          type = attrsOf str;
          readOnly = true;
          default =
            mapAttrs (_: i: "${cfg.registry.host}/${i.imageName}:${i.imageTag}") cfg.images
            // mapAttrs (name: tag: "${cfg.registry.host}/${name}:${tag}") cfg.ciImages;
          description = "The image reference a manifest uses for each of `images` and `ciImages`.";
        };
      };

      config = let
        missing = lib.filter (n: !(cfg.registry.publishers ? ${n})) (lib.attrNames cfg.ciImages);
        invalidData = lib.concatLists (lib.mapAttrsToList (_: secrets:
            lib.concatLists (lib.mapAttrsToList (_: secret:
                lib.concatLists (lib.mapAttrsToList (k: d:
                    lib.optional ((d.key == null) == (d.template == null)) "data.${k}")
                  secret.data))
              secrets))
          cfg.secrets);
      in {
        assertions = [
          {
            assertion = invalidData == [];
            message = "cosmos.k8s.secrets: set exactly one of key and template for ${lib.concatStringsSep ", " invalidData}";
          }
          {
            assertion = missing == [];
            message = "cosmos.k8s.ciImages without a publisher in k8s/registry.nix: ${lib.concatStringsSep ", " missing}";
          }
        ];

        services.k3s = {
          enable = true;
          role = "server";
          nodeName = "endeavour";
          disable = ["traefik" "servicelb"];
          gracefulNodeShutdown.enable = true;
          extraFlags = [
            "--default-local-storage-path=/tank/k8s"
            "--cluster-cidr=${podPrefix4},${podPrefix6}"
            "--service-cidr=${servicePrefix4},${servicePrefix6}"
            # For IPv6 the static address on `own`: eno1's come from the KPN Box and may be late or change.
            "--node-ip=${cfg.lanAddress},${ownAddress6}"
            # From 443: Envoy's mesh-only TLS listener.
            "--service-node-port-range=443-32767"
            # Mesh and LAN only: a NodePort is never reachable from a public interface.
            "--kube-proxy-arg=nodeport-addresses=100.64.0.0/10,192.168.2.0/24"
            "--resolv-conf=/etc/rancher/k3s/resolv.conf"
            "--secrets-encryption"
            # k8s.cilium is the pod network.
            "--flannel-backend=none"
            # Cilium enforces policies. NetBird's forward filter needs its exact ACL mark, which kube-router's netpol marks
            # change; so does kube-proxy's masquerade: a NodePort reached over the mesh is externalTrafficPolicy Local.
            "--disable-network-policy"
            "--tls-san=endeavour.nb.lvdar.nl"
            # Each restart leaves its pods Failed/Succeeded; above 100 the oldest are deleted (upstream default 12500).
            "--kube-controller-manager-arg=terminated-pod-gc-threshold=100"
            # kanidm is the login; break-glass is the admin kubeconfig on endeavour.
            "--kube-apiserver-arg=oidc-issuer-url=https://auth.lvdar.nl/oauth2/openid/kubernetes"
            "--kube-apiserver-arg=oidc-client-id=kubernetes"
            "--kube-apiserver-arg=oidc-username-claim=preferred_username"
            "--kube-apiserver-arg=oidc-username-prefix=oidc:"
            "--kube-apiserver-arg=oidc-groups-claim=kubernetes_groups"
            "--kube-apiserver-arg=oidc-groups-prefix=oidc:"
            # kanidm signs ES256; the apiserver accepts only RS256 unless told otherwise.
            "--kube-apiserver-arg=oidc-signing-algs=ES256"
          ];

          manifests = {
            kubernetes-admins.content = {
              apiVersion = "rbac.authorization.k8s.io/v1";
              kind = "ClusterRoleBinding";
              metadata.name = "oidc-cluster-admins";
              roleRef = {
                apiGroup = "rbac.authorization.k8s.io";
                kind = "ClusterRole";
                name = "cluster-admin";
              };
              subjects = [
                {
                  apiGroup = "rbac.authorization.k8s.io";
                  kind = "Group";
                  name = "oidc:cluster-admin";
                }
              ];
            };

            argocd-root.content = {
              apiVersion = "argoproj.io/v1alpha1";
              kind = "Application";
              metadata = {
                name = "apps";
                namespace = "argocd";
              };
              spec = {
                project = "default";
                source = {
                  repoURL = target.repository;
                  targetRevision = target.branch;
                  path = "${target.rootPath}/apps";
                };
                destination = {
                  server = "https://kubernetes.default.svc";
                  namespace = "argocd";
                };
                syncPolicy.automated = {
                  prune = true;
                  selfHeal = true;
                };
              };
            };
          };

          autoDeployCharts.argo-cd = {
            repo = "https://argoproj.github.io/argo-helm";
            name = "argo-cd";
            version = "10.20.9";
            hash = "sha256-SEblvYcHoibUhgVr0CLju3cfH72a68mONPdFFvdkI+g=";
            targetNamespace = "argocd";
            createNamespace = true;
            values = {
              dex.enabled = false;
              notifications.enabled = false;
              configs = {
                cm = {
                  url = argoUrl;
                  # kanidm is the only login; break-glass is `k3s kubectl` on endeavour.
                  "admin.enabled" = false;
                  "oidc.config" = builtins.toJSON {
                    name = "kanidm";
                    issuer = "https://auth.lvdar.nl/oauth2/openid/argocd";
                    clientID = "argocd";
                    enablePKCEAuthentication = true;
                    requestedScopes = ["openid" "profile" "email" "argocd_roles"];
                  };
                  # Argo assesses no Application health by default; the app of apps needs it to order sync waves.
                  "resource.customizations.health.argoproj.io_Application" = ''
                    hs = {}
                    hs.status = "Progressing"
                    hs.message = ""
                    if obj.status ~= nil then
                      if obj.status.health ~= nil then
                        hs.status = obj.status.health.status
                        if obj.status.health.message ~= nil then
                          hs.message = obj.status.health.message
                        end
                      end
                    end
                    return hs
                  '';
                };
                rbac = {
                  scopes = "[argocd_roles]";
                  "policy.csv" = "g, admin, role:admin";
                };
              };
              # Reached through Gateway `edge` at argocd.lvdar.nl, on its own TLS.
              server.service.type = "ClusterIP";
              controller.metrics.enabled = true;
            };
          };
        };

        cosmos.services.app-ingress.names."argocd.lvdar.nl" = {
          exposure = "mesh";
          https = "argo-cd-argocd-server.argocd.svc.cluster.local:443";
        };

        # The chart is k3s's, so Argo's own route is a nixidy application of its own.
        cosmos.k8s.isolation.argocd = {
          edge = [8080];
          scrape = [8082];
          kubeApi = true;
          gaia = true;
        };
        cosmos.k8s.applications.argocd = {
          createNamespace = false;
          annotations."argocd.argoproj.io/sync-wave" = "30";
          # argocd-server picks this Secret up by name and serves it itself.
          yamls = map builtins.toJSON [
            {
              apiVersion = "cert-manager.io/v1";
              kind = "Certificate";
              metadata = {
                name = "argocd-server-tls";
                namespace = "argocd";
              };
              spec = {
                secretName = "argocd-server-tls";
                dnsNames = ["argocd.lvdar.nl"];
                issuerRef = {
                  name = "letsencrypt";
                  kind = "ClusterIssuer";
                };
              };
            }
            {
              apiVersion = "gateway.networking.k8s.io/v1";
              kind = "TLSRoute";
              metadata = {
                name = "argocd";
                namespace = "argocd";
              };
              spec = {
                parentRefs = [(edge.parentRef // {sectionName = "mesh";})];
                hostnames = ["argocd.lvdar.nl"];
                rules = [
                  {
                    backendRefs = [
                      {
                        name = "argo-cd-argocd-server";
                        port = 443;
                      }
                    ];
                  }
                ];
              };
            }
          ];
        };

        # The policies are public, so they cannot name the home's IPv6 prefix; pods are kept out of it here.
        networking.firewall = {
          extraCommands = ''
            for chain in INPUT FORWARD; do
              ip6tables -w -D $chain -s ${podPrefix6} -d ${homePrefix6} -j REJECT 2>/dev/null || true
              ip6tables -w -I $chain 1 -s ${podPrefix6} -d ${homePrefix6} -j REJECT
            done
          '';
          extraStopCommands = ''
            for chain in INPUT FORWARD; do
              ip6tables -w -D $chain -s ${podPrefix6} -d ${homePrefix6} -j REJECT 2>/dev/null || true
            done
          '';
        };

        # The API server, for kubectl from voyager over the mesh.
        cosmos.services.netbird.client.exposedPorts = [6443];

        # The host's resolv.conf names 127.0.0.1, unreachable from a pod.
        environment.etc."rancher/k3s/resolv.conf".text = "nameserver ${cfg.lanAddress}\n";

        systemd.services.k8s-registry-seed = lib.mkIf (cfg.images != {}) {
          description = "Push the config-built images to the k3s registry";
          wantedBy = ["multi-user.target"];
          after = ["k3s.service"];
          path = [pkgs.skopeo pkgs.curl];
          serviceConfig = {
            # simple, not oneshot: the registry only exists once Argo has synced, and a switch waits for a oneshot to finish.
            Type = "simple";
            RemainAfterExit = true;
            Restart = "on-failure";
            RestartSec = 30;
            LoadCredential = "pusher:${config.sops.secrets."registry/pusher-password".path}";
          };
          script = ''
            # Any HTTP answer means zot is up: /v2/ is 401 without credentials, so no -f.
            for _ in $(seq 1 120); do
              curl -s -o /dev/null http://${registryAddress}/v2/ && break
              sleep 5
            done
            curl -s -o /dev/null http://${registryAddress}/v2/ || exit 1
            REGISTRY_AUTH_FILE=$(mktemp)
            export REGISTRY_AUTH_FILE
            echo '{}' > "$REGISTRY_AUTH_FILE"
            trap 'rm -f "$REGISTRY_AUTH_FILE"' EXIT
            skopeo --insecure-policy login --tls-verify=false -u pusher --password-stdin ${registryAddress} < "$CREDENTIALS_DIRECTORY/pusher"
            ${lib.concatStrings (lib.mapAttrsToList (_: i: ''
                ref=${registryAddress}/${i.imageName}:${i.imageTag}
                skopeo --insecure-policy inspect --tls-verify=false docker://$ref >/dev/null 2>&1 \
                  || ${i} | skopeo --insecure-policy copy --dest-tls-verify=false \
                    docker-archive:/dev/stdin docker://$ref
              '')
              cfg.images)}
          '';
        };

        # The node password, not all of /etc/rancher: a bind mount there hides the resolv.conf above.
        cosmos.system.impermanence.persist.directories = ["/etc/rancher/node"];

        systemd.tmpfiles.rules = [
          "d /tank/k8s 0700 root root -"
          "d /tank/k8s-test 0700 root root -"
          "d /persist/var/backup/cnpg 0700 root root -"
          "d ${backupDir} 0700 root root -"
        ];

        cosmos.services.restic.paths = ["/persist/var/backup/cnpg" backupDir];

        systemd.services.k3s = {
          unitConfig.RequiresMountsFor = [serverDir "/var/lib/rancher/k3s/agent" "/tank/k8s" "/tank/media"];
          requires = ["k3s-state-mounted.service"];
          after = ["k3s-state-mounted.service"];
          # SQLite's default is /var/tmp on the system SSD: a write then waits for that disk, wherever the database is.
          environment.SQLITE_TMPDIR = "/run/k3s-sqlite";
          serviceConfig = {
            RuntimeDirectory = "k3s-sqlite";
            RuntimeDirectoryMode = "0700";
          };
        };

        # zfs-mount leaves no mount unit to require, and without the dataset k3s starts a new, empty cluster.
        # Not AssertPathIsMountPoint: a failed assert never reaches `failed`, so notify-failure stays silent.
        systemd.services.k3s-state-mounted = {
          description = "Check that k3s's state dataset is mounted";
          after = ["zfs-mount.service"];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${lib.getExe' pkgs.util-linux "mountpoint"} ${serverDir}";
          };
        };

        systemd.services.k3s-backup = {
          description = "Backup of k3s's database, token and keys";
          path = [pkgs.sqlite];
          # After the CNPG dumps at 01:30, before restic at 02:00.
          startAt = "01:45";
          serviceConfig = {
            Type = "oneshot";
            UMask = "0077";
          };
          # VACUUM INTO, not .backup: it reads in one transaction, while .backup restarts on every write k3s makes.
          script = ''
            new=${backupDir}/new
            rm -rf "$new"
            mkdir -p "$new/db"
            sqlite3 "file:${serverDir}/db/state.db?mode=rw" "VACUUM INTO '$new/db/state.db'"
            check=$(sqlite3 "$new/db/state.db" "PRAGMA integrity_check")
            if [ "$check" != ok ]; then
              echo "integrity_check: $check" >&2
              exit 1
            fi
            cp -a ${serverDir}/{token,tls,cred} "$new/"
            rm -rf ${backupDir}/current
            mv "$new" ${backupDir}/current
          '';
        };

        sops = {
          secrets = {
            "registry/pusher-password".generate = {
              rule = "alnum";
              length = 32;
            };
            "registry/reader-password".generate = {
              rule = "alnum";
              length = 32;
            };
          };

          templates = {
            # k3s reads this at start; zot (k8s.registry) listens on the node's NodePort.
            "k3s-registries.yaml" = {
              path = "/etc/rancher/k3s/registries.yaml";
              restartUnits = ["k3s.service"];
              content = builtins.toJSON {
                mirrors.${cfg.registry.host}.endpoint = ["http://${registryAddress}"];
                configs.${registryAddress}.auth = {
                  username = "reader";
                  password = config.sops.placeholder."registry/reader-password";
                };
              };
            };
          };
        };
      };
    };
  };
}
