# k8s.downloads — sabnzbd and transmission sharing one gluetun WireGuard sidecar's network, on endeavour's k3s.
{
  den,
  lib,
  ...
}: let
  edge = import ./_edge.nix;
  static = import ./_nixidy/static-volume.nix;
  media = import ../services/_media.nix;

  # The owners of the data on the host; pinned now that no NixOS module declares them.
  sabnzbdUid = 986;
  transmissionUid = 70;

  ports = {
    sabnzbd = 6336;
    transmission = 9091;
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

  # The image's custom-init hook runs after its own settings.json edits, before the daemon starts.
  # The *arrs remove a torrent once transmission stops it at this ratio.
  seedScript = ''
    #!/bin/bash
    s=/config/settings.json
    echo -E "$(jq '."ratio-limit-enabled" = true | ."ratio-limit" = 5' "$s")" >"$s"
  '';

  # The Proton peer the old namespace dialled. Hand-synced with the key in keys/proton/private-key.
  vpn = {
    address = "10.2.0.2/32";
    publicKey = "D8Sqlj3TYwwnTkycV08HAlxcXXS3Ura4oamz8rB5ImM=";
    endpointIp = "103.69.224.4";
    endpointPort = "51820";
  };

  # The NixOS service's HOME was the state dir, so transmission's settings sit in the XDG path below it.
  transmissionConfig = static.mk "transmission" "config" "${media.arrStateDir}/transmission/.config/transmission-daemon";
  torrents = static.mk "transmission" "torrents" "${media.root}/torrents";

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

    kanidm-provision = lib.recursiveUpdate (import ../services/_netbird-groups.nix "netbird-sabnzbd") (import ../services/_netbird-groups.nix "netbird-transmission");

    nixos = {
      cosmos.k8s = {
        secrets.downloads.gluetun.data.WIREGUARD_PRIVATE_KEY.key = "keys/proton/private-key";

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
              configMaps.transmission-init.data."seed-limits.sh" = seedScript;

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

              # A changed hook does not restart the pod on its own.
              deployments.sabnzbd.spec.template.metadata.annotations = {
                "checksum/hooks" = builtins.hashString "sha256" hookScript;
                "checksum/transmission-init" = builtins.hashString "sha256" seedScript;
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
                    FIREWALL_INPUT_PORTS = value (lib.concatMapStringsSep "," toString [ports.sabnzbd ports.transmission ports.health]);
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
                    WHITELIST = value "127.0.0.1,10.42.*";
                    # transmission 4 refuses a Host it does not list: the route's and the *arrs' Service names.
                    HOST_WHITELIST = value "transmission.lvdar.nl,transmission,transmission.downloads,transmission.downloads.svc,transmission.downloads.svc.cluster.local";
                  };
                  volumeMounts = {
                    "/config".name = "transmission-config";
                    "${media.root}/torrents".name = "torrents";
                    "/custom-cont-init.d" = {
                      name = "transmission-init";
                      readOnly = true;
                    };
                  };
                };

                volumes = {
                  hooks.configMap.name = "gluetun-hooks";
                  # The image skips scripts without the executable bit.
                  transmission-init.configMap = {
                    name = "transmission-init";
                    defaultMode = 493;
                  };
                  transmission-config.persistentVolumeClaim.claimName = transmissionConfig.claim;
                  torrents.persistentVolumeClaim.claimName = torrents.claim;
                };
              };
            }
          ];
        };
      };

      users.users = {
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
