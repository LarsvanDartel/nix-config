# services.k3s — single-node k3s on endeavour; Argo CD syncs manifests/prod from main.
{
  inputs,
  lib,
  ...
}: let
  target = import ../k8s/_nixidy/target.nix;
  edge = import ../k8s/_edge.nix;
  argoUrl = "https://argocd.lvdar.nl";
in {
  den.aspects.services.k3s = {
    kanidm-provision = lib.recursiveUpdate (import ./_netbird-groups.nix "netbird-k8s-test") {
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

    # Ungated like every app with its own login; without the scope map kanidm issues no token.
    netbird-service = {host, ...}: {
      argocd = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.types) attrsOf bool deferredModule enum package str submodule;
      inherit (lib.attrsets) concatMapAttrs filterAttrs mapAttrs mapAttrs';

      cfg = config.cosmos.k8s;
      commonSecrets = "${builtins.toString inputs.nix-secrets}/hosts/common/secrets.yaml";

      registryAddress = "${cfg.nodeAddress}:5500";

      secretKey = ns: name: k: "k8s/${ns}/${name}/${k}";
      eachSecret = f: concatMapAttrs (ns: concatMapAttrs (name: f ns name)) cfg.secrets;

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
                  type = str;
                  description = "The sops key holding the value.";
                };
                file = mkOption {
                  type = enum ["host" "common"];
                  default = "host";
                  description = "The host's own secrets file or hosts/common, the one kanidm also reads OAuth secrets from.";
                };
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
          description = "Kubernetes Secrets by namespace and name, rendered from sops into k3s's auto-deploy manifests.";
        };

        manifestDir = mkOption {
          type = str;
          readOnly = true;
          default = "/var/lib/rancher/k3s/server/manifests";
          description = "k3s's auto-deploy directory, where sops-nix renders the Secret manifests.";
        };

        nodeAddress = mkOption {
          type = str;
          description = "The node's mesh address: helper NodePorts and the host services pods push to.";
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
      in {
        assertions = [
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
            "--service-node-port-range=1024-32767"
            # Mesh and LAN only: a NodePort is never reachable from a public interface.
            "--kube-proxy-arg=nodeport-addresses=100.64.0.0/10,192.168.2.0/24"
            "--resolv-conf=/etc/rancher/k3s/resolv.conf"
            "--secrets-encryption"
            # NetBird's forward filter needs its exact ACL mark, and kube-router's netpol marks clear a bit of it;
            # for the same reason a NodePort reached over the mesh is externalTrafficPolicy Local (no masquerade mark).
            "--disable-network-policy"
            "--tls-san=endeavour.nb.lvdar.nl"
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
                params."server.insecure" = true;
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
              # Reached through Gateway `edge` at argocd.lvdar.nl.
              server.service.type = "ClusterIP";
              controller.metrics.enabled = true;
            };
          };
        };

        # The chart is k3s's, so Argo's own route is a nixidy application of its own.
        cosmos.k8s.applications.argocd = {
          createNamespace = false;
          annotations."argocd.argoproj.io/sync-wave" = "30";
          resources.httpRoutes.argocd.spec = {
            parentRefs = [edge.parentRef];
            hostnames = ["argocd.lvdar.nl"];
            rules = [
              {
                backendRefs = [
                  {
                    name = "argo-cd-argocd-server";
                    port = 80;
                  }
                ];
              }
            ];
          };
        };

        # The API server, for kubectl from voyager over the mesh.
        cosmos.services.netbird.client.exposedPorts = [6443];

        # CoreDNS forwards to unbound on cni0; the host's resolv.conf names 127.0.0.1, unreachable from a pod.
        environment.etc."rancher/k3s/resolv.conf".text = "nameserver 10.42.0.1\n";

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
            LoadCredential = "pusher:${config.sops.secrets."keys/registry/pusher-password".path}";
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

        networking.firewall.trustedInterfaces = ["cni0" "flannel.1"];

        # The node password, not all of /etc/rancher: a bind mount there hides the resolv.conf above.
        cosmos.system.impermanence.persist.directories = ["/etc/rancher/node" "/var/lib/rancher/k3s/server"];

        systemd.tmpfiles.rules = [
          "d /tank/k8s 0700 root root -"
          "d /tank/k8s-test 0700 root root -"
          "d /persist/var/backup/cnpg 0700 root root -"
        ];

        cosmos.services.restic.paths = ["/persist/var/backup/cnpg"];

        systemd.services.k3s = {
          unitConfig.RequiresMountsFor = ["/var/lib/rancher/k3s/agent" "/tank/k8s" "/tank/media"];
          # containerd loads its default pod profile with apparmor_parser from PATH, or no pod starts.
          path = lib.mkIf config.security.apparmor.enable [pkgs.apparmor-parser];
        };

        sops = {
          secrets =
            eachSecret (ns: name: secret:
              mapAttrs' (k: d: {
                name = secretKey ns name k;
                value =
                  {inherit (d) key;}
                  // lib.optionalAttrs (d.file == "common") {sopsFile = commonSecrets;};
              })
              secret.data)
            // {
              "keys/registry/pusher-password" = {};
              "keys/registry/reader-password" = {};
            };

          # The Namespace lets k3s apply the Secret before Argo syncs the application.
          templates =
            eachSecret (ns: name: secret: {
              "k8s-${ns}-${name}.json" = {
                path = "${cfg.manifestDir}/secret-${ns}-${name}.yaml";
                # k3s re-reads a linked manifest only when the link itself changes; a restart re-checks every one.
                restartUnits = ["k3s.service"];
                content = builtins.toJSON {
                  apiVersion = "v1";
                  kind = "List";
                  items = [
                    {
                      apiVersion = "v1";
                      kind = "Namespace";
                      metadata.name = ns;
                    }
                    {
                      apiVersion = "v1";
                      kind = "Secret";
                      metadata = {
                        inherit name;
                        namespace = ns;
                      };
                      inherit (secret) type;
                      data = mapAttrs (k: _: config.sops.placeholder.${secretKey ns name k}) (filterAttrs (_: d: d.base64) secret.data);
                      stringData = mapAttrs (k: _: config.sops.placeholder.${secretKey ns name k}) (filterAttrs (_: d: !d.base64) secret.data);
                    }
                  ];
                };
              };
            })
            // {
              # k3s reads this at start; zot (k8s.registry) listens on the node's NodePort.
              "k3s-registries.yaml" = {
                path = "/etc/rancher/k3s/registries.yaml";
                restartUnits = ["k3s.service"];
                content = builtins.toJSON {
                  mirrors.${cfg.registry.host}.endpoint = ["http://${registryAddress}"];
                  configs.${registryAddress}.auth = {
                    username = "reader";
                    password = config.sops.placeholder."keys/registry/reader-password";
                  };
                };
              };
            };
        };
      };
    };
  };
}
