# k8s.lidarr — music library manager, gated by NetBird, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;
  media = import ../services/_media.nix;

  # The owner of the state dir on the host; the image's init drops to these.
  uid = 306;
  port = 8686;
in {
  den.aspects.k8s.lidarr = {
    includes = [
      den.aspects.services.k3s
      den.aspects.services.media
    ];

    # Gated: the *arrs have API keys only, no login; this identity gate is their only auth.
    netbird-service = {host, ...}: {
      lidarr.targets = edge.targets {inherit host;};
    };

    kanidm-provision = edge.meshOrigin ["lidarr"] (import ../services/_netbird-groups.nix "netbird-lidarr");

    nixos.cosmos.k8s = {
      secrets.lidarr.lidarr.data.LIDARR__AUTH__APIKEY = {
        key = "lidarr/api-key";
        generate = {
          rule = "hex";
          length = 16;
        };
      };

      isolation.lidarr = {
        edge = [port];
        to = {
          downloads = [6336 9091];
          prowlarr = [9696];
        };
        internet = true;
      };

      applications.lidarr.templates.webApp.lidarr = {
        image = "lscr.io/linuxserver/lidarr:3.1.6.5079-ls53";
        inherit port;
        hostnames = ["lidarr.lvdar.nl"];
        # An interactive search waits on every indexer, FlareSolverr's 60 s included.
        requestTimeout = "300s";
        supplementalGroups = [media.gid];
        envFrom = ["lidarr"];

        env = {
          PUID = toString uid;
          PGID = toString media.gid;
          TZ = "Europe/Amsterdam";
        };

        volumes = {
          config.path = "${media.arrStateDir}/lidarr";
          config.mountPath = "/config";
          # Same path as on the host: lidarr and the download clients store absolute paths.
          media.path = media.root;
          # Its own dataset (fast/usenet): idmapped mounts do not carry submounts.
          usenet.path = "${media.root}/usenet";
        };
      };
    };
  };
}
