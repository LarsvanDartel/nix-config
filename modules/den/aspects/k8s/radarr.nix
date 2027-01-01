# k8s.radarr — movie library manager, gated by NetBird, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;
  media = import ../services/_media.nix;

  # The owner of the state dir on the host; the image's init drops to these.
  uid = 275;
  port = 7878;
in {
  den.aspects.k8s.radarr = {
    includes = [
      den.aspects.services.k3s
      den.aspects.services.media
    ];

    # Gated: the *arrs have API keys only, no login; this identity gate is their only auth.
    netbird-service = {host, ...}: {
      radarr.targets = edge.targets {inherit host;};
    };

    kanidm-provision = edge.meshOrigin ["radarr"] (import ../services/_netbird-groups.nix "netbird-radarr");

    nixos.cosmos.k8s = {
      secrets.radarr.radarr.data.RADARR__AUTH__APIKEY = {
        key = "radarr/api-key";
        generate = {
          rule = "hex";
          length = 16;
        };
      };

      isolation.radarr = {
        edge = [port];
        to = {
          downloads = [6336 9091];
          prowlarr = [9696];
        };
        internet = true;
      };

      applications.radarr = {
        templates.webApp.radarr = {
          image = "lscr.io/linuxserver/radarr:7.0.3.10918-ls331";
          inherit port;
          hostnames = ["radarr.lvdar.nl"];
          # An interactive search waits on every indexer, FlareSolverr's 60 s included.
          requestTimeout = "300s";
          supplementalGroups = [media.gid];
          envFrom = ["radarr"];

          env = {
            PUID = toString uid;
            PGID = toString media.gid;
            TZ = "Europe/Amsterdam";
          };

          volumes = {
            config.path = "${media.arrStateDir}/radarr";
            config.mountPath = "/config";
            # Same path as on the host: radarr and the download clients store absolute paths.
            media.path = media.root;
            # Its own dataset (fast/usenet): idmapped mounts do not carry submounts.
            usenet.path = "${media.root}/usenet";
          };
        };

        # The host's transcode job and lingarr call the API here, over the mesh address.
        resources.services.radarr-host.spec = {
          type = "NodePort";
          externalTrafficPolicy = "Local";
          selector."app.kubernetes.io/name" = "radarr";
          ports.http = {
            inherit port;
            targetPort = port;
            nodePort = port;
          };
        };
      };
    };
  };
}
