# k8s.sonarr — TV library manager, gated by NetBird, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;
  media = import ../services/_media.nix;

  # The owner of the state dir on the host; the image's init drops to these.
  uid = 274;
  port = 8989;
in {
  den.aspects.k8s.sonarr = {
    includes = [
      den.aspects.services.k3s
      den.aspects.services.media
    ];

    # Gated: the *arrs have API keys only, no login; this identity gate is their only auth.
    netbird-service = {host, ...}: {
      sonarr.targets = edge.targets {inherit host;};
    };

    kanidm-provision = edge.meshOrigin ["sonarr"] (import ../services/_netbird-groups.nix "netbird-sonarr");

    nixos.cosmos.k8s = {
      secrets.sonarr.sonarr.data.SONARR__AUTH__APIKEY = {
        key = "sonarr/api-key";
        generate = {
          rule = "hex";
          length = 16;
        };
      };

      isolation.sonarr = {
        edge = [port];
        to = {
          downloads = [6336 9091];
          prowlarr = [9696];
        };
        internet = true;
      };

      applications.sonarr = {
        templates.webApp.sonarr = {
          # The v5 line, as the host ran: its database is past what v4 accepts.
          image = "lscr.io/linuxserver/sonarr:develop-5.0.0.2997-ls211";
          inherit port;
          hostnames = ["sonarr.lvdar.nl"];
          # An interactive search waits on every indexer, FlareSolverr's 60 s included.
          requestTimeout = "300s";
          supplementalGroups = [media.gid];
          envFrom = ["sonarr"];

          env = {
            PUID = toString uid;
            PGID = toString media.gid;
            TZ = "Europe/Amsterdam";
          };

          volumes = {
            config.path = "${media.arrStateDir}/sonarr";
            config.mountPath = "/config";
            # Same path as on the host: sonarr and the download clients store absolute paths.
            media.path = media.root;
            # Its own dataset (fast/usenet): idmapped mounts do not carry submounts.
            usenet.path = "${media.root}/usenet";
          };
        };

        # The host's transcode job and lingarr call the API here, over the mesh address.
        resources.services.sonarr-host.spec = {
          type = "NodePort";
          externalTrafficPolicy = "Local";
          selector."app.kubernetes.io/name" = "sonarr";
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
