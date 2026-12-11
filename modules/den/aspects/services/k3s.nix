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
      inherit (lib.types) attrsOf deferredModule enum str submodule;
      inherit (lib.attrsets) concatMapAttrs mapAttrs mapAttrs';

      cfg = config.cosmos.k8s;
      commonSecrets = "${builtins.toString inputs.nix-secrets}/hosts/common/secrets.yaml";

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
      };

      config = {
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
          ];

          manifests = {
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

        # CoreDNS forwards to unbound on cni0; the host's resolv.conf names 127.0.0.1, unreachable from a pod.
        environment.etc."rancher/k3s/resolv.conf".text = "nameserver 10.42.0.1\n";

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
          secrets = eachSecret (ns: name: secret:
            mapAttrs' (k: d: {
              name = secretKey ns name k;
              value =
                {inherit (d) key;}
                // lib.optionalAttrs (d.file == "common") {sopsFile = commonSecrets;};
            })
            secret.data);

          # The Namespace lets k3s apply the Secret before Argo syncs the application.
          templates = eachSecret (ns: name: secret: {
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
                    stringData = mapAttrs (k: _: config.sops.placeholder.${secretKey ns name k}) secret.data;
                  }
                ];
              };
            };
          });
        };
      };
    };
  };
}
