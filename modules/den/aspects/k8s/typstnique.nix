# k8s.typstnique — the typstnique app, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;
  pinRev = import ./_pin-rev.nix;
  port = 3030;

  # The owner of the data on the host; pinned now that no NixOS module declares it.
  uid = 969;
  dataDir = "/var/lib/typstnique";
in {
  # Only its commit: the repo's CI pushes the image tagged with it.
  tack.inputs.typstnique = {
    url = "knot:did:plc:6a3m23qfarmtw43jgrzvwbcy";
    type = "fetch";
    group = "own";
  };

  den.aspects.k8s.typstnique = {
    includes = [den.aspects.services.k3s];

    netbird-service = {host, ...}: {
      typstnique = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    nixos = {config, ...}: {
      users = {
        users.typstnique = {
          isSystemUser = true;
          inherit uid;
          group = "typstnique";
        };
        groups.typstnique.gid = uid;
      };

      cosmos.k8s = {
        ciImages.typstnique = pinRev "typstnique";

        # The image sets only its LEPTOS_* paths.
        isolation.typstnique.edge = [port];

        applications.typstnique.resources.deployments.typstnique.spec.template.spec.containers.typstnique.workingDir = dataDir;
        applications.typstnique.templates.webApp.typstnique = {
          image = config.cosmos.k8s.imageRefs.typstnique;
          inherit port;
          hostnames = ["typstnique.lvdar.nl"];
          env = {
            LEPTOS_SITE_ADDR = "0.0.0.0:${toString port}";
            DATABASE_URL = "sqlite:${dataDir}/typstnique.db";
            RUST_LOG = "info,hyper=warn,sqlx=warn,tower=warn";
          };
          runAs = {
            inherit uid;
            gid = uid;
          };
          # restic backs this path up (hosts/endeavour.nix).
          volumes.data = {
            path = "/persist${dataDir}";
            mountPath = dataDir;
          };
        };
      };
    };
  };
}
