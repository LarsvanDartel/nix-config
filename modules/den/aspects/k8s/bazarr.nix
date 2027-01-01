# k8s.bazarr — subtitles for whatever radarr and sonarr fetched, gated by NetBird, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;
  media = import ../services/_media.nix;

  # The owner of the config dir on the host; pinned and declared so NixOS never reallocates it.
  uid = 984;
  stateDir = "${media.arrStateDir}/bazarr";
  port = 6767;
in {
  den.aspects.k8s.bazarr = {
    includes = [
      den.aspects.services.k3s
      den.aspects.services.media
    ];

    # Gated: the *arrs have API keys only, no login; this identity gate is their only auth.
    netbird-service = {host, ...}: {
      bazarr.targets = edge.targets {inherit host;};
    };

    kanidm-provision = edge.meshOrigin ["bazarr"] (import ../services/_netbird-groups.nix "netbird-bazarr");

    nixos = {
      cosmos.k8s.isolation.bazarr = {
        edge = [port];
        to = {
          sonarr = [8989];
          radarr = [7878];
        };
        internet = true;
      };

      cosmos.k8s.applications.bazarr.templates.webApp.bazarr = {
        image = "lscr.io/linuxserver/bazarr:v1.6.3-ls377";
        inherit port;
        hostnames = ["bazarr.lvdar.nl"];
        # A manual subtitle search waits on every provider.
        requestTimeout = "300s";

        env = {
          PUID = toString uid;
          PGID = toString media.gid;
          TZ = "Europe/Amsterdam";
        };

        volumes = {
          config = {
            path = stateDir;
            mountPath = "/config";
          };
          # Its radarr/sonarr path mappings and subtitle writes use the host's absolute paths.
          media.path = media.root;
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
