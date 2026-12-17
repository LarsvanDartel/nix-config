# k8s.radarr — movie library manager, gated by NetBird, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;

  # The owner of the state dir on the host; the image's init drops to these.
  uid = 275;
  mediaGid = 987;
  port = 7878;
in {
  den.aspects.k8s.radarr = {
    includes = [den.aspects.services.k3s];

    # Gated: the *arrs have API keys only, no login; this identity gate is their only auth.
    netbird-service = {host, ...}: {
      radarr.targets = edge.targets {inherit host;};
    };

    kanidm-provision = import ../services/_netbird-groups.nix "netbird-radarr";

    nixos.cosmos.k8s = {
      secrets.radarr.radarr.data.RADARR__AUTH__APIKEY.key = "keys/radarr/api-key";

      applications.radarr = {
        templates.webApp.radarr = {
          image = "lscr.io/linuxserver/radarr:7.0.3.10918-ls331";
          inherit port;
          hostnames = ["radarr.lvdar.nl"];
          supplementalGroups = [mediaGid];
          envFrom = ["radarr"];

          env = {
            PUID = toString uid;
            PGID = toString mediaGid;
            TZ = "Europe/Amsterdam";
          };

          volumes = {
            config.path = "/persist/var/lib/arr/radarr";
            config.mountPath = "/config";
            # Same path as on the host: radarr and the download clients store absolute paths.
            media.path = "/tank/media";
            # Its own dataset (fast/usenet): idmapped mounts do not carry submounts.
            usenet.path = "/tank/media/usenet";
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
