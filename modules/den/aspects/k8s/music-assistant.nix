# k8s.music-assistant — Music Assistant: Spotify and /tank's music on the house's Cast devices, on endeavour's k3s.
{
  den,
  lib,
  ...
}: let
  edge = import ./_edge.nix;
  media = import ../services/_media.nix;

  id = 930;
  port = 8095;
  streamPort = 8099;
  # Reserved in the KPN Box, as is the MAC below; see docs/src/networking.md#the-home-lan.
  address = "192.168.2.105";
  lan = import ./_nixidy/lan-interface.nix {
    namespace = "music-assistant";
    inherit address;
    mac = "02:00:c0:a8:02:69";
  };
  stateDir = "/persist/var/lib/music-assistant";
  image = "ghcr.io/music-assistant/server:2.11.2";

  # Settings of the UI only, merged into the stored ones on every start. Without the addresses it may hand
  # Cast devices and browsers its pod address, which nothing on the LAN reaches.
  settings = ''
    import json, pathlib

    path = pathlib.Path("/data/settings.json")
    data = json.loads(path.read_text()) if path.exists() else {}
    for domain, values in {
        "streams": {"bind_port": ${toString streamPort}, "publish_ip": "${address}"},
        "webserver": {"base_url": "http://${address}:${toString port}"},
    }.items():
        stored = data.setdefault("core", {}).setdefault(domain, {"domain": domain})
        stored.setdefault("values", {}).update(values)
    new = path.with_suffix(".new")
    new.write_text(json.dumps(data))
    new.replace(path)
  '';

  # Playing Spotify's daylist would serve the previous fetch from MA's cache, so it bypasses that cache.
  resolver = "/app/venv/lib/python3.14/site-packages/music_assistant/controllers/player_queues/media_resolver.py";
  daylist = lib.warnIf (image != "ghcr.io/music-assistant/server:2.11.2") "music-assistant was bumped: check whether playing the daylist still needs the patch in k8s/music-assistant.nix" ''
    import pathlib

    source = pathlib.Path("${resolver}").read_text()
    old = "force_refresh = playlist.is_dynamic\n"
    new = 'force_refresh = playlist.is_dynamic or any(m.item_id == "37i9dQZF1EP6YuccBxUcC1" for m in playlist.provider_mappings)\n'
    assert source.count(old) == 1, "daylist patch no longer applies"
    pathlib.Path("/patched/media_resolver.py").write_text(source.replace(old, new))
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

      cosmos.k8s.isolation.music-assistant = {
        edge = [port];
        mesh.tcp = [port];
        to.home-assistant = [8123];
        internet = true;
      };

      cosmos.k8s.applications.music-assistant = {
        yamls = [lan.yaml];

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
          deployments.music-assistant.spec.template = {
            # Cast devices are found through mDNS, which does not cross the pod network.
            metadata.annotations = lan.annotation;
            spec = {
              volumes.patched.emptyDir = {};
              initContainers.settings = {
                inherit image;
                command = ["/app/venv/bin/python" "-c" settings];
                securityContext = unprivileged;
                volumeMounts."/data".name = "data";
              };
              initContainers.daylist = {
                inherit image;
                command = ["/app/venv/bin/python" "-c" daylist];
                securityContext = unprivileged;
                volumeMounts."/patched".name = "patched";
              };
              containers.music-assistant = {
                securityContext = unprivileged;
                volumeMounts.${resolver} = {
                  name = "patched";
                  subPath = "media_resolver.py";
                  readOnly = true;
                };
              };
            };
          };

          # The mobile app, over the mesh.
          services.music-assistant-host.spec = {
            type = "NodePort";
            externalTrafficPolicy = "Local";
            selector."app.kubernetes.io/name" = "music-assistant";
            ports.http = {
              inherit port;
              targetPort = port;
              nodePort = port;
            };
          };
        };
      };
    };
  };
}
