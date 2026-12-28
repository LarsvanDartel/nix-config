# k8s.music-assistant — Music Assistant: Spotify and /tank's music on the house's Cast devices, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;
  media = import ../services/_media.nix;

  id = 930;
  port = 8095;
  # Not its default 8097: firefly's NodePort takes that on every address of the host.
  streamPort = 8099;
  stateDir = "/persist/var/lib/music-assistant";
  image = "ghcr.io/music-assistant/server:2.11.2";

  # The stream port is a setting in the UI only, so it is merged into the stored settings on every start.
  settings = ''
    import json, pathlib

    path = pathlib.Path("/data/settings.json")
    data = json.loads(path.read_text()) if path.exists() else {}
    streams = data.setdefault("core", {}).setdefault("streams", {"domain": "streams"})
    streams.setdefault("values", {})["bind_port"] = ${toString streamPort}
    new = path.with_suffix(".new")
    new.write_text(json.dumps(data))
    new.replace(path)
  '';

  unprivileged = {
    allowPrivilegeEscalation = false;
    capabilities.drop = ["ALL"];
  };
in {
  den.aspects.k8s.music-assistant = {
    includes = [
      den.aspects.services.k3s
      den.aspects.services.media
    ];

    # Gated on top of its own login: whoever opens it first creates the admin account.
    netbird-service = {host, ...}: {
      music.targets = edge.targets {inherit host;};
    };

    kanidm-provision = import ../services/_netbird-groups.nix "netbird-music";

    nixos = {
      users = {
        users.music-assistant = {
          isSystemUser = true;
          uid = id;
          group = "music-assistant";
        };
        groups.music-assistant.gid = id;
      };

      systemd.tmpfiles.rules = ["d ${stateDir} 0750 ${toString id} ${toString id} - -"];

      cosmos.services.restic.paths = [stateDir];

      # The mobile app cannot pass the NetBird gate, so it connects over the mesh.
      cosmos.services.netbird.client.exposedPorts = [port];

      networking.firewall = {
        # The Cast devices fetch the audio here.
        interfaces.eno1.allowedTCPPorts = [streamPort];
        # voyager only: Home Assistant and Spotify send the browser to the LAN address to sign in.
        extraCommands = ''
          iptables -A nixos-fw -i eno1 -p tcp -s 192.168.2.100 --dport ${toString port} -j nixos-fw-accept
        '';
      };

      cosmos.k8s.applications.music-assistant = {
        templates.webApp.music-assistant = {
          inherit image port;
          hostnames = ["music.lvdar.nl"];
          # The UI is a WebSocket held open; Envoy's 15 s default would cut it.
          requestTimeout = "0s";
          runAs = {
            uid = id;
            gid = id;
          };
          supplementalGroups = [media.gid];
          # Required with hostNetwork.
          hostUsers = true;
          volumes = {
            data = {
              path = stateDir;
              mountPath = "/data";
            };
            music = {
              path = "${media.root}/library/music";
              mountPath = "/media/music";
              readOnly = true;
            };
          };
          env = {
            TZ = "Europe/Amsterdam";
            HOME = "/tmp";
          };
        };

        resources = {
          # hostNetwork is refused under baseline.
          namespaces.music-assistant.metadata.labels."pod-security.kubernetes.io/enforce" = "privileged";

          deployments.music-assistant.spec.template.spec = {
            # Cast devices are found through mDNS, which does not cross the pod network.
            hostNetwork = true;
            dnsPolicy = "ClusterFirstWithHostNet";
            initContainers.settings = {
              inherit image;
              command = ["/app/venv/bin/python" "-c" settings];
              securityContext = unprivileged;
              volumeMounts."/data".name = "data";
            };
            containers.music-assistant = {
              securityContext = unprivileged;
              ports.http.hostPort = port;
            };
          };
        };
      };
    };
  };
}
