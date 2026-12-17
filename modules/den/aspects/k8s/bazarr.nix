# k8s.bazarr — subtitles for whatever radarr and sonarr fetched, gated by NetBird, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;

  # The owner of the config dir on the host; pinned now that no NixOS module declares it.
  uid = 984;
  mediaGid = 987;
  stateDir = "/persist/var/lib/arr/bazarr";
  port = 6767;
in {
  den.aspects.k8s.bazarr = {
    includes = [den.aspects.services.k3s];

    # Gated: the *arrs have API keys only, no login; this identity gate is their only auth.
    netbird-service = {host, ...}: {
      bazarr.targets = edge.targets {inherit host;};
    };

    kanidm-provision = import ../services/_netbird-groups.nix "netbird-bazarr";

    nixos = {
      cosmos.k8s.applications.bazarr.templates.webApp.bazarr = {
        image = "lscr.io/linuxserver/bazarr:v1.6.3-ls377";
        inherit port;
        hostnames = ["bazarr.lvdar.nl"];

        env = {
          PUID = toString uid;
          PGID = toString mediaGid;
          TZ = "Europe/Amsterdam";
        };

        volumes = {
          config = {
            path = stateDir;
            mountPath = "/config";
          };
          # Its radarr/sonarr path mappings and subtitle writes use the host's absolute paths.
          media.path = "/tank/media";
        };
      };

      users.users.bazarr = {
        isSystemUser = true;
        inherit uid;
        group = "media";
      };
    };
  };
}
