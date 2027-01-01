# k8s.prowlarr — indexer manager feeding the other *arrs their searches, gated by NetBird, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;
  media = import ../services/_media.nix;

  # The owner of the state dir on the host; pinned and declared so NixOS never reallocates it. The image's init drops to these.
  uid = 987;
  port = 9696;
in {
  den.aspects.k8s.prowlarr = {
    includes = [
      den.aspects.services.k3s
      den.aspects.services.media
    ];

    # Gated: the *arrs have API keys only, no login; this identity gate is their only auth.
    netbird-service = {host, ...}: {
      prowlarr.targets = edge.targets {inherit host;};
    };

    kanidm-provision = edge.meshOrigin ["prowlarr"] (import ../services/_netbird-groups.nix "netbird-prowlarr");

    nixos = {
      users.users.prowlarr = {
        isSystemUser = true;
        inherit uid;
        group = "media";
      };

      cosmos.k8s.secrets.prowlarr.prowlarr.data.PROWLARR__AUTH__APIKEY = {
        key = "prowlarr/api-key";
        generate = {
          rule = "hex";
          length = 16;
        };
      };

      cosmos.k8s.isolation.prowlarr = {
        edge = [port];
        to = {
          sonarr = [8989];
          radarr = [7878];
          lidarr = [8686];
          flaresolverr = [8191];
        };
        internet = true;
      };

      cosmos.k8s.applications.prowlarr = {
        templates.webApp.prowlarr = {
          image = "lscr.io/linuxserver/prowlarr:3.1.0.5799-ls173";
          inherit port;
          hostnames = ["prowlarr.lvdar.nl"];
          # A manual search waits on every indexer, FlareSolverr's 60 s included.
          requestTimeout = "300s";
          envFrom = ["prowlarr"];

          env = {
            PUID = toString uid;
            PGID = toString media.gid;
            TZ = "Europe/Amsterdam";
            PROWLARR__LOG__ANALYTICSENABLED = "false";
          };

          volumes.config = {
            path = "${media.arrStateDir}/prowlarr";
            mountPath = "/config";
          };
        };

        # The host-side *arrs call prowlarr here, over the mesh address, until they move too.
        resources.services.prowlarr-host.spec = {
          type = "NodePort";
          externalTrafficPolicy = "Local";
          selector."app.kubernetes.io/name" = "prowlarr";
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
