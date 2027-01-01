# k8s.downloads — sabnzbd, transmission and slskd sharing one gluetun WireGuard sidecar's network, on endeavour's k3s.
{
  den,
  lib,
  ...
}: let
  edge = import ./_edge.nix;
  static = import ./_nixidy/static-volume.nix;
  media = import ../services/_media.nix;
  soulseek = import ./_soulseek.nix;

  # The owners of the data on the host; pinned now that no NixOS module declares them.
  sabnzbdUid = 986;
  transmissionUid = 70;

  ports = {
    sabnzbd = 6336;
    transmission = 9091;
    slskd = soulseek.port;
    health = 9999;
  };

  # gluetun runs this when Proton assigns a port, on every (re)connect: transmission has no way to follow it.
  hookScript = ''
    #!/bin/sh
    # Backgrounded: gluetun waits for this command and the clients start only after its tunnel is up.
    port=$1
    rpc=http://127.0.0.1:${toString ports.transmission}/transmission/rpc
    (
      for _ in $(seq 1 300); do
        # The first request is refused with 409, and the refusal carries the session id.
        sid=$(wget -S -qO /dev/null --post-data '{}' "$rpc" 2>&1 | awk 'tolower($1) == "x-transmission-session-id:" {print $2}' | tr -d '\r')
        if [ -n "$sid" ] && wget -qO /dev/null --header "X-Transmission-Session-Id: $sid" --post-data "{\"method\":\"session-set\",\"arguments\":{\"peer-port\":$port}}" "$rpc"; then
          echo "transmission peer-port set to $port"
          exit 0
        fi
        sleep 2
      done
      echo "transmission RPC unreachable, peer-port not set to $port" >&2
    ) >/proc/1/fd/1 2>&1 &
  '';

  # configobj as sabnzbd.ini: keys, then [section]/[[subsection]] at increasing depth.
  toConfigObj = let
    render = depth: attrs: let
      sections = lib.filterAttrs (_: builtins.isAttrs) attrs;
      keys = lib.filterAttrs (_: v: !builtins.isAttrs v) attrs;
      br = s: lib.concatStrings (lib.replicate depth s);
    in
      lib.concatStrings (lib.mapAttrsToList (k: v: "${k} = ${toString v}\n") keys)
      + lib.concatStrings (lib.mapAttrsToList (k: v: "${br "["}${k}${br "]"}\n${render (depth + 1) v}") sections);
  in
    render 1;

  # Ints, not bools: sabnzbd reads 0/1. Keys left out keep their runtime value.
  sabnzbdSettings = let
    category = order: name: {
      inherit name order;
      pp = 3;
      script = "Default";
      dir = "${media.root}/usenet/${name}";
      priority = -100;
    };
  in {
    misc = {
      inet_exposure = 4;
      host = "::";
      port = ports.sabnzbd;
      download_dir = "${media.root}/usenet/.incomplete";
      complete_dir = "${media.root}/usenet/manual";
      dirscan_dir = "${media.root}/usenet/watch";
      host_whitelist = "endeavour, sabnzbd.lvdar.nl, sabnzbd.downloads.svc";
      local_ranges = "127.0.0.0/8, 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10";
      permissions = "775";
      download_free = "150G";
      enable_unrar = 1;
      enable_7zip = 1;
      enable_filejoin = 1;
      enable_tsjoin = 1;
      enable_par_cleanup = 1;
    };
    # pp on every category, "*" included: an empty pp turns post-processing off.
    categories = {
      "*" = {
        name = "*";
        order = 0;
        pp = 3;
        script = "Default";
        priority = 0;
        dir = "";
      };
      radarr = category 1 "radarr";
      sonarr = category 2 "sonarr";
      lidarr = category 3 "lidarr";
    };
    servers.eweka = {
      name = "eweka";
      displayname = "Eweka";
      host = "news.eweka.nl";
      port = 563;
      timeout = 60;
      connections = 8;
      ssl = 1;
      ssl_verify = 3;
      enable = 1;
      required = 0;
      optional = 0;
      priority = 0;
    };
  };

  # Declared settings and secrets win over the runtime file; the merge lands in a temp file first.
  sabnzbdInit = ''
    #!/bin/bash
    set -euo pipefail
    ini=/config/sabnzbd.ini
    touch "$ini"
    tmp=$(mktemp)
    /lsiopy/bin/python3 /nix-sabnzbd/config_merge.py "$ini" /nix-sabnzbd/settings.ini /nix-sabnzbd-secrets/secrets.ini >"$tmp"
    cat "$tmp" >"$ini"
    rm "$tmp"
  '';

  transmissionSettings = {
    download-dir = "${media.root}/torrents";
    incomplete-dir-enabled = true;
    incomplete-dir = "${media.root}/torrents/.incomplete";
    watch-dir-enabled = true;
    watch-dir = "${media.root}/torrents/.watch";
    umask = "002";
    rpc-bind-address = "0.0.0.0";
    rpc-port = ports.transmission;
    rpc-url = "/transmission/";
    rpc-authentication-required = false;
    rpc-whitelist-enabled = true;
    rpc-whitelist = "127.0.0.1,10.42.*";
    # transmission 4 refuses a Host it does not list: the route's and the *arrs' Service names.
    rpc-host-whitelist-enabled = true;
    rpc-host-whitelist = "transmission.lvdar.nl,transmission,transmission.downloads,transmission.downloads.svc,transmission.downloads.svc.cluster.local";
    blocklist-enabled = true;
    blocklist-url = "https://github.com/Naunter/BT_BlockLists/raw/master/bt_blocklists.gz";
    utp-enabled = false;
    preferred_transports = ["tcp"];
    encryption = 1;
    port-forwarding-enabled = false;
    anti-brute-force-enabled = true;
    anti-brute-force-threshold = 10;
    message-level = 3;
    # The *arrs remove a torrent once transmission stops it at this ratio.
    ratio-limit-enabled = true;
    ratio-limit = 5;
  };

  # The image's custom-init hook runs after its own settings.json edits, before the daemon starts; gluetun's hook sets peer-port afterwards.
  transmissionInit = ''
    #!/bin/bash
    cat /nix-transmission/settings.json >/config/settings.json
  '';

  # The Proton peer the old namespace dialled. Hand-synced with the key in proton/private-key.
  vpn = {
    address = "10.2.0.2/32";
    publicKey = "D8Sqlj3TYwwnTkycV08HAlxcXXS3Ura4oamz8rB5ImM=";
    endpointIp = "103.69.224.4";
    endpointPort = "51820";
  };

  # The NixOS service's HOME was the state dir, so transmission's settings sit in the XDG path below it.
  transmissionConfig = static.mk "transmission" "config" "${media.arrStateDir}/transmission/.config/transmission-daemon";
  torrents = static.mk "transmission" "torrents" "${media.root}/torrents";
  slskdState = "${media.arrStateDir}/slskd";
  slskdConfig = static.mk "slskd" "app" slskdState;
  slskdData = static.mk "slskd" "soulseek" soulseek.root;

  value = v: {value = v;};
in {
  den.aspects.k8s.downloads = {
    includes = [
      den.aspects.services.k3s
      den.aspects.services.media
    ];

    # Gated: the web UI's login is its only auth, and the *arrs reach it in-cluster.
    netbird-service = {host, ...}: {
      sabnzbd.targets = edge.targets {inherit host;};
      transmission.targets = edge.targets {inherit host;};
    };

    kanidm-provision = edge.meshOrigin ["sabnzbd" "transmission"] (lib.recursiveUpdate (import ../services/_netbird-groups.nix "netbird-sabnzbd") (import ../services/_netbird-groups.nix "netbird-transmission"));

    nixos = {
      config,
      pkgs,
      ...
    }: let
      ref = key: config.cosmos.k8s.sopsRef {inherit key;};
    in {
      cosmos.k8s = {
        secrets.downloads = {
          gluetun.data.WIREGUARD_PRIVATE_KEY.key = "proton/private-key";
          # The Soulseek account is created by its first login; the web login has no route, only the pod network.
          slskd.data = {
            SLSKD_SLSK_USERNAME = {
              key = "slskd/soulseek-username";
              generate = {
                rule = "alnum";
                length = 12;
              };
            };
            SLSKD_SLSK_PASSWORD = {
              key = "slskd/soulseek-password";
              generate.rule = "alnum";
            };
            SLSKD_PASSWORD = {
              key = "slskd/web-password";
              generate.rule = "alnum";
            };
            SLSKD_API_KEY = {
              key = "slskd/api-key";
              generate = {
                rule = "hex";
                length = 16;
              };
            };
          };
          sabnzbd-secrets.data."secrets.ini".template = ''
            [misc]
            api_key = """${ref "sabnzbd/api-key"}"""
            [servers]
            [[eweka]]
            username = """${ref "sabnzbd/eweka-username"}"""
            password = """${ref "sabnzbd/eweka-password"}"""
          '';
        };

        isolation.downloads = {
          # slskd's port is opened by k8s.soularr, its only client.
          edge = [6336 9091];
          internet = true;
        };

        applications.downloads = {
          templates.webApp.sabnzbd = {
            image = "lscr.io/linuxserver/sabnzbd:5.2.0-ls288";
            port = ports.sabnzbd;
            hostnames = ["sabnzbd.lvdar.nl"];
            # gluetun's tun device and firewall need the host's user namespace.
            hostUsers = true;
            env = {
              PUID = toString sabnzbdUid;
              PGID = toString media.gid;
            };
            volumes = {
              config = {
                path = "${media.arrStateDir}/sabnzbd";
                mountPath = "/config";
              };
              # The arrs' categories store absolute paths, so the mount point is the host path.
              usenet.path = "${media.root}/usenet";
            };
          };

          resources = lib.mkMerge [
            transmissionConfig.resources
            torrents.resources
            slskdConfig.resources
            slskdData.resources
            {
              httpRoutes.transmission.spec = {
                parentRefs = [edge.parentRef];
                hostnames = ["transmission.lvdar.nl"];
                rules = [
                  {
                    backendRefs = [
                      {
                        name = "transmission";
                        port = ports.transmission;
                      }
                    ];
                  }
                ];
              };

              # privileged: gluetun opens /dev/net/tun, which containerd withholds from unprivileged containers.
              namespaces.downloads.metadata.labels."pod-security.kubernetes.io/enforce" = "privileged";

              configMaps.gluetun-hooks.data."transmission-port.sh" = hookScript;
              configMaps.transmission-init.data."settings.sh" = transmissionInit;
              configMaps.transmission-settings.data."settings.json" = builtins.toJSON transmissionSettings;
              configMaps.sabnzbd-init.data."merge-settings.sh" = sabnzbdInit;
              configMaps.sabnzbd-settings.data = {
                "settings.ini" = toConfigObj sabnzbdSettings;
                "config_merge.py" = builtins.readFile (pkgs.path + "/nixos/modules/services/networking/sabnzbd/config_merge.py");
              };

              # The Service's http port is the HTTPRoute's; this one is the clients' URL, sabnzbd.downloads.svc:6336.
              services.sabnzbd.spec.ports.sabnzbd = {
                port = ports.sabnzbd;
                targetPort = ports.sabnzbd;
              };

              services.transmission.spec = {
                selector."app.kubernetes.io/name" = "sabnzbd";
                ports.http = {
                  port = ports.transmission;
                  targetPort = ports.transmission;
                };
              };

              services.slskd.spec = {
                selector."app.kubernetes.io/name" = "sabnzbd";
                ports.http = {
                  port = ports.slskd;
                  targetPort = ports.slskd;
                };
              };

              # A changed hook does not restart the pod on its own.
              deployments.sabnzbd.spec.template.metadata.annotations = {
                "checksum/hooks" = builtins.hashString "sha256" hookScript;
                "checksum/transmission-init" = builtins.hashString "sha256" (transmissionInit + builtins.toJSON transmissionSettings);
                "checksum/sabnzbd-settings" = builtins.hashString "sha256" (sabnzbdInit + toConfigObj sabnzbdSettings);
              };

              deployments.sabnzbd.spec.template.spec = {
                # gluetun's resolver sends the clients' lookups through the tunnel; the cluster's would leave it.
                dnsPolicy = "None";
                dnsConfig.nameservers = ["127.0.0.1"];

                # A native sidecar: the clients start only once its startup probe says the tunnel is up.
                initContainers.gluetun = {
                  image = "qmcgaw/gluetun:v3.41.3";
                  restartPolicy = "Always";
                  securityContext.privileged = true;
                  env = {
                    VPN_SERVICE_PROVIDER = value "custom";
                    VPN_TYPE = value "wireguard";
                    WIREGUARD_ADDRESSES = value vpn.address;
                    WIREGUARD_PUBLIC_KEY = value vpn.publicKey;
                    WIREGUARD_ENDPOINT_IP = value vpn.endpointIp;
                    WIREGUARD_ENDPOINT_PORT = value vpn.endpointPort;
                    # The cluster must stay reachable outside the tunnel, or no *arr could answer.
                    FIREWALL_OUTBOUND_SUBNETS = value "10.42.0.0/16,10.43.0.0/16";
                    # The health port is for kubelet's probe, which gluetun's firewall would otherwise drop.
                    FIREWALL_INPUT_PORTS = value (lib.concatMapStringsSep "," toString [ports.sabnzbd ports.transmission ports.slskd ports.health]);
                    HEALTH_SERVER_ADDRESS = value ":${toString ports.health}";
                    # Proton's NAT-PMP port; gluetun opens it in its firewall and hands it to the hook.
                    VPN_PORT_FORWARDING = value "on";
                    VPN_PORT_FORWARDING_PROVIDER = value "protonvpn";
                    VPN_PORT_FORWARDING_UP_COMMAND = value "/bin/sh /hooks/transmission-port.sh {{PORT}}";
                  };
                  envFrom = [{secretRef.name = "gluetun";}];
                  startupProbe = {
                    httpGet = {
                      path = "/";
                      port = ports.health;
                    };
                    periodSeconds = 5;
                    failureThreshold = 60;
                  };
                  # A container restarted inside its pod finds its old policy rules and fails on them.
                  lifecycle.postStart.exec.command = ["/bin/sh" "-c" "(ip rule del table 51820; ip -6 rule del table 51820) || true"];
                  resources.limits.memory = "1Gi";
                  volumeMounts."/hooks" = {
                    name = "hooks";
                    readOnly = true;
                  };
                };

                containers.transmission = {
                  image = "lscr.io/linuxserver/transmission:4.1.5-r0-ls376";
                  env = {
                    PUID = value (toString transmissionUid);
                    PGID = value (toString media.gid);
                  };
                  volumeMounts = {
                    "/config".name = "transmission-config";
                    "${media.root}/torrents".name = "torrents";
                    "/custom-cont-init.d" = {
                      name = "transmission-init";
                      readOnly = true;
                    };
                    "/nix-transmission" = {
                      name = "transmission-settings";
                      readOnly = true;
                    };
                  };
                };

                # Shares nothing and has no inbound port: transmission holds the VPN's forwarded one.
                containers.slskd = {
                  image = "slskd/slskd:0.26.2";
                  env = {
                    PUID = value (toString soulseek.uid);
                    PGID = value (toString media.gid);
                    # Lidarr moves the finished files, through the media group.
                    SLSKD_UMASK = value "0002";
                    SLSKD_HTTP_PORT = value (toString ports.slskd);
                    SLSKD_NO_HTTPS = value "true";
                    SLSKD_NO_VERSION_CHECK = value "true";
                    SLSKD_DOWNLOADS_DIR = value soulseek.downloads;
                    SLSKD_INCOMPLETE_DIR = value soulseek.incomplete;
                  };
                  envFrom = [{secretRef.name = "slskd";}];
                  volumeMounts = {
                    "/app".name = "slskd-app";
                    ${soulseek.root}.name = "slskd-soulseek";
                  };
                };

                containers.sabnzbd.volumeMounts = {
                  "/custom-cont-init.d" = {
                    name = "sabnzbd-init";
                    readOnly = true;
                  };
                  "/nix-sabnzbd" = {
                    name = "sabnzbd-settings";
                    readOnly = true;
                  };
                  "/nix-sabnzbd-secrets" = {
                    name = "sabnzbd-secrets";
                    readOnly = true;
                  };
                };

                volumes = {
                  hooks.configMap.name = "gluetun-hooks";
                  # The image skips scripts without the executable bit.
                  transmission-init.configMap = {
                    name = "transmission-init";
                    defaultMode = 493;
                  };
                  transmission-settings.configMap.name = "transmission-settings";
                  sabnzbd-init.configMap = {
                    name = "sabnzbd-init";
                    defaultMode = 493;
                  };
                  sabnzbd-settings.configMap.name = "sabnzbd-settings";
                  sabnzbd-secrets.secret.secretName = "sabnzbd-secrets";
                  transmission-config.persistentVolumeClaim.claimName = transmissionConfig.claim;
                  torrents.persistentVolumeClaim.claimName = torrents.claim;
                  slskd-app.persistentVolumeClaim.claimName = slskdConfig.claim;
                  slskd-soulseek.persistentVolumeClaim.claimName = slskdData.claim;
                };
              };
            }
          ];
        };
      };

      systemd.tmpfiles.rules = let
        owned = mode: dir: "d ${dir} ${mode} ${toString soulseek.uid} ${toString media.gid} - -";
      in
        [(owned "0750" slskdState)] ++ map (owned "2775") [soulseek.root soulseek.downloads soulseek.incomplete];

      users.users = {
        soulseek = {
          isSystemUser = true;
          inherit (soulseek) uid;
          group = "media";
        };
        sabnzbd = {
          isSystemUser = true;
          uid = sabnzbdUid;
          group = "media";
        };
        transmission = {
          isSystemUser = true;
          uid = transmissionUid;
          group = "media";
        };
      };
    };
  };
}
