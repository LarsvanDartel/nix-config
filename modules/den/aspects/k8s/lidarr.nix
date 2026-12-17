# k8s.lidarr — music library manager, gated by NetBird, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;

  # The owner of the state dir on the host; the image's init drops to these.
  uid = 306;
  mediaGid = 987;
  port = 8686;
in {
  den.aspects.k8s.lidarr = {
    includes = [den.aspects.services.k3s];

    # Gated: the *arrs have API keys only, no login; this identity gate is their only auth.
    netbird-service = {host, ...}: {
      lidarr.targets = edge.targets {inherit host;};
    };

    kanidm-provision = import ../services/_netbird-groups.nix "netbird-lidarr";

    nixos.cosmos.k8s.applications.lidarr.templates.webApp.lidarr = {
      image = "lscr.io/linuxserver/lidarr:3.1.6.5079-ls53";
      inherit port;
      hostnames = ["lidarr.lvdar.nl"];
      supplementalGroups = [mediaGid];

      env = {
        PUID = toString uid;
        PGID = toString mediaGid;
        TZ = "Europe/Amsterdam";
      };

      volumes = {
        config.path = "/persist/var/lib/arr/lidarr";
        config.mountPath = "/config";
        # Same path as on the host: lidarr and the download clients store absolute paths.
        media.path = "/tank/media";
        # Its own dataset (fast/usenet): idmapped mounts do not carry submounts.
        usenet.path = "/tank/media/usenet";
      };
    };
  };
}
