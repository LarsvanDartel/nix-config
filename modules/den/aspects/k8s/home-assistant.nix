# k8s.home-assistant — Home Assistant and the Matter server, both on the host network, on endeavour's k3s.
{
  den,
  inputs,
  ...
}: let
  edge = import ./_edge.nix;
  static = import ./_nixidy/static-volume.nix;

  id = 932;
  port = 8123;
  stateDir = "/persist/var/lib/home-assistant";
  matterDir = "/persist/var/lib/matter-server";
  matterData = static.mk "matter-server" "data" matterDir;
  matterLabels."app.kubernetes.io/name" = "matter-server";
  image = "ghcr.io/home-assistant/home-assistant:2026.12.3";
  domain = "hass.lvdar.nl";

  # No `homeassistant:` block: it would lock the location and URLs in the UI, and this repository is public.
  configuration = ''
    default_config:
    automation: !include automations.yaml
    script: !include scripts.yaml
    scene: !include scenes.yaml
    auth_oidc:
      client_id: home-assistant
      discovery_url: https://auth.lvdar.nl/oauth2/openid/home-assistant/.well-known/openid-configuration
      display_name: Kanidm
      id_token_signing_alg: ES256
      groups_scope: home_assistant_roles
      claims:
        groups: home_assistant_roles
      # Read once, when a first login creates the user.
      roles:
        admin: admin
        user: user
      features:
        automatic_person_creation: true
        # A first login takes over the local account of the same name, without its second factor.
        automatic_user_linking: true
  '';

  # Areas everyone but an administrator may see and control. Anything else, or in no area, stays hidden.
  sharedAreas = ["kitchen" "living_room"];

  # Replaces Home Assistant's own file, as the UI has no per-room rights. Compare it with upstream's on a version bump.
  policies = ''
    from .const import CAT_ENTITIES, POLICY_READ, SUBCAT_ALL

    ADMIN_POLICY = {CAT_ENTITIES: True}
    USER_POLICY = {CAT_ENTITIES: {"area_ids": dict.fromkeys(${builtins.toJSON sharedAreas}, True)}}
    READ_ONLY_POLICY = {CAT_ENTITIES: {SUBCAT_ALL: {POLICY_READ: True}}}
  '';

  # Not `http:` in the YAML: that is imported once as a trial and dropped unless confirmed within 5 minutes.
  # The whole slot, because Home Assistant does not fill in defaults for a stored one.
  httpStore = builtins.toJSON {
    version = 3;
    minor_version = 2;
    key = "http";
    data = {
      stable = {
        server_port = port;
        use_x_forwarded_for = true;
        # Pods, and netbird-proxy's mesh address: without the latter every visitor looks like the proxy.
        trusted_proxies = ["10.42.0.0/16" "100.64.0.0/10"];
        ip_ban_enabled = true;
        login_attempts_threshold = 10;
        cors_allowed_origins = ["https://cast.home-assistant.io"];
        ssl_profile = "intermediate_v6";
        ssl_peer_certificate_remote = false;
        use_x_frame_options = true;
        created_at = "2026-12-26T00:00:00+00:00";
        error = null;
        error_message = null;
      };
      pending = null;
      yaml_migration_done = true;
    };
  };

  unprivileged = {
    allowPrivilegeEscalation = false;
    capabilities.drop = ["ALL"];
  };
in {
  # Runs inside Home Assistant with all its rights: a fixed release, bumped by hand after reading the diff.
  tack.inputs.ha-ikea-bilresa = {
    url = "github:Vituhlos/ha-ikea-bilresa/v0.6.1";
    type = "fetch";
    group = "services";
  };

  den.aspects.k8s.home-assistant = {
    includes = [den.aspects.services.k3s];

    # Its own login: the phone app cannot pass the gate.
    netbird-service = {host, ...}: {
      hass = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    kanidm-provision = {
      groups = {
        home-assistant-users = {
          overwriteMembers = false;
          members = ["lvdar"];
        };
        home-assistant-admins.members = ["lvdar"];
      };
      oauth2.home-assistant = {
        displayName = "Home Assistant";
        public = true;
        # Matches the local usernames, for the account linking.
        preferShortUsername = true;
        originUrl = "https://${domain}/auth/oidc/callback";
        originLanding = "https://${domain}/auth/oidc/welcome";
        scopeMaps.home-assistant-users = ["openid" "profile" "email" "home_assistant_roles"];
        claimMaps.home_assistant_roles = {
          joinType = "array";
          valuesByGroup = {
            home-assistant-users = ["user"];
            home-assistant-admins = ["admin"];
          };
        };
      };
    };

    nixos = {
      config,
      pkgs,
      ...
    }: {
      # A wrong password answers 200, so only Home Assistant's own log shows it.
      imports = [
        (import ./_crowdsec.nix {
          namespace = "home-assistant";
          container = "home-assistant";
          collection = "crowdsecurity/home-assistant";
          type = "home-assistant";
        })
      ];

      # Copies, not store links: the pod mounts the image as a volume, where /nix/store is not at the root.
      cosmos.k8s.images.home-assistant-components = pkgs.dockerTools.streamLayeredImage {
        name = "home-assistant-components";
        extraCommands = ''
          cp -r --no-preserve=mode \
            ${pkgs.home-assistant-custom-components.auth_oidc}/custom_components/auth_oidc \
            ${pkgs.home-assistant-custom-components.adaptive_lighting}/custom_components/adaptive_lighting \
            ${inputs.ha-ikea-bilresa}/custom_components/ikea_bilresa \
            .
        '';
      };

      users = {
        users.home-assistant = {
          isSystemUser = true;
          uid = id;
          group = "home-assistant";
        };
        groups.home-assistant.gid = id;
      };

      systemd.tmpfiles.rules = map (dir: "d ${dir} 0750 ${toString id} ${toString id} - -") [stateDir matterDir];

      # The Matter fabric's keys are in matterDir: without them every device has to be paired again.
      cosmos.services.restic.paths = [stateDir matterDir];

      networking.firewall = {
        interfaces.eno1 = {
          allowedTCPPorts = [port];
          # mDNS: how Matter devices and border routers are found.
          allowedUDPPorts = [5353];
        };
        # Sleepy Thread sensors report after conntrack forgot the flow. Don't raise its timeouts instead:
        # unbound's DNS flows would fill the table.
        extraCommands = ''
          ip6tables -A nixos-fw -i eno1 -p udp -s fc00::/7 -j nixos-fw-accept
        '';
      };

      cosmos.k8s.applications.home-assistant = {lib, ...}: {
        templates.webApp.home-assistant = {
          inherit image port;
          hostnames = [domain];
          # The UI is a WebSocket held open; Envoy's 15 s default would cut it.
          requestTimeout = "0s";
          runAs = {
            uid = id;
            gid = id;
          };
          # Required with hostNetwork.
          hostUsers = true;
          volumes.config = {
            path = stateDir;
            mountPath = "/config";
          };
          env = {
            TZ = "Europe/Amsterdam";
            HOME = "/tmp";
            PYTHONMALLOC = "mimalloc";
          };
        };

        resources = lib.mkMerge [
          matterData.resources
          {
            # hostNetwork is refused under baseline.
            namespaces.home-assistant.metadata.labels."pod-security.kubernetes.io/enforce" = "privileged";

            configMaps.home-assistant.data = {
              "configuration.yaml" = configuration;
              "http.json" = httpStore;
              "system_policies.py" = policies;
            };

            deployments.home-assistant.spec.template = {
              # A changed config file does not restart the pod on its own.
              metadata.annotations."checksum/config" = builtins.hashString "sha256" (configuration + httpStore + policies);
              spec = {
                # mDNS and Thread's IPv6 do not cross the pod network.
                hostNetwork = true;
                dnsPolicy = "ClusterFirstWithHostNet";
                # A missing include puts Home Assistant in recovery mode.
                initContainers.files = {
                  inherit image;
                  command = [
                    "sh"
                    "-ec"
                    ''
                      cd /config
                      touch automations.yaml scripts.yaml scenes.yaml
                      mkdir -p .storage
                      install -m 600 /settings/http.json .storage/http
                    ''
                  ];
                  securityContext = unprivileged;
                  volumeMounts = {
                    "/config".name = "config";
                    "/settings" = {
                      name = "settings";
                      readOnly = true;
                    };
                  };
                };
                containers.home-assistant = {
                  # The image's s6 init needs root.
                  command = ["python3" "-P" "-m" "homeassistant" "--config" "/config"];
                  securityContext = unprivileged;
                  ports.http.hostPort = port;
                  volumeMounts = {
                    "/config/configuration.yaml" = {
                      name = "settings";
                      subPath = "configuration.yaml";
                      readOnly = true;
                    };
                    "/usr/src/homeassistant/homeassistant/auth/permissions/system_policies.py" = {
                      name = "settings";
                      subPath = "system_policies.py";
                      readOnly = true;
                    };
                    "/config/custom_components" = {
                      name = "components";
                      readOnly = true;
                    };
                  };
                };
                volumes = {
                  settings.configMap.name = "home-assistant";
                  components.image.reference = config.cosmos.k8s.imageRefs.home-assistant-components;
                };
              };
            };

            deployments.matter-server.spec = {
              replicas = 1;
              strategy.type = "Recreate";
              selector.matchLabels = matterLabels;
              template = {
                metadata.labels = matterLabels;
                spec = {
                  hostNetwork = true;
                  dnsPolicy = "ClusterFirstWithHostNet";
                  hostUsers = true;
                  enableServiceLinks = false;
                  securityContext = {
                    seccompProfile.type = "RuntimeDefault";
                    # Not the image's 1000: that is `nixos` on the host.
                    runAsUser = id;
                    runAsGroup = id;
                  };
                  containers.matter-server = {
                    image = "ghcr.io/matter-js/matterjs-server:1.6.2";
                    env = lib.mapAttrs (_: value: {inherit value;}) {
                      # The API has no login; only Home Assistant, on the same host, uses it.
                      LISTEN_ADDRESS = "127.0.0.1";
                      PRIMARY_INTERFACE = "eno1";
                      BLE_PROXY = "true";
                      THREAD_REST_PROBE_PORT = "8080";
                      MATTER_LOG_FORMAT = "plain";
                      TZ = "Europe/Amsterdam";
                    };
                    securityContext = unprivileged;
                    volumeMounts."/data".name = "data";
                  };
                  volumes.data.persistentVolumeClaim.claimName = matterData.claim;
                };
              };
            };
          }
        ];
      };
    };
  };
}
