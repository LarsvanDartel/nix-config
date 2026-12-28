# k8s.seerr — media request front-end for users other than the admin, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;
  media = import ../services/_media.nix;

  # Not upstream's 5055: traccar's osmand protocol holds that.
  port = 4055;

  # The owner of the data on the host; pinned now that no NixOS module declares it.
  uid = 971;
  stateDir = "${media.arrStateDir}/seerr";
in {
  den.aspects.k8s.seerr = {
    includes = [
      den.aspects.services.k3s
      den.aspects.services.media
    ];

    netbird-service = {host, ...}: {
      seerr = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: {
      cosmos.k8s = {
        images.seerr = pkgs.dockerTools.streamLayeredImage {
          name = "seerr";
          contents = [pkgs.seerr pkgs.cacert];
          extraCommands = "mkdir -m 1777 tmp";
          config = {
            Entrypoint = [(lib.getExe pkgs.seerr)];
            # Without it Node trusts no CA in the image: "unable to get local issuer certificate".
            Env = ["SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"];
            ExposedPorts."${toString port}/tcp" = {};
          };
        };

        isolation.seerr = {
          edge = [port];
          to = {
            sonarr = [8989];
            radarr = [7878];
            jellyfin = [8096];
          };
          mail = true;
          internet = true;
        };

        applications.seerr.templates.webApp.seerr = {
          image = config.cosmos.k8s.imageRefs.seerr;
          inherit port;
          hostnames = ["seerr.lvdar.nl"];
          runAs = {
            inherit uid;
            gid = uid;
          };
          volumes.config = {
            path = stateDir;
            mountPath = "/config";
          };
          env = {
            PORT = toString port;
            CONFIG_DIRECTORY = "/config";
            # Defaults to debug: every scheduled job and synced title.
            LOG_LEVEL = "info";
          };
        };
      };

      users = {
        users.seerr = {
          isSystemUser = true;
          inherit uid;
          group = "seerr";
        };
        groups.seerr.gid = uid;
      };
    };
  };
}
