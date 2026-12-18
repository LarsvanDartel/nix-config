# k8s.gewis-aoc — aoc.lvdar.nl, the live puzzle for the GEWIS Advent of Code talk, on endeavour's k3s.
{
  den,
  inputs,
  ...
}: let
  edge = import ./_edge.nix;

  publicPort = 3032;
  # Who solved first. Mesh-only on purpose: a NodePort, never a netbird-service.
  adminPort = 3033;

  # The owner of the data on the host; pinned now that no NixOS module declares it.
  uid = 941;
  dataDir = "/var/lib/gewis-aoc";
in {
  tack.inputs.gewis-aoc = {
    url = "knot:did:plc:aomkxcjtprbtc6rzsho5rexe";
    group = "own";
    follows.launchpad = "launchpad";
  };

  den.aspects.k8s.gewis-aoc = {
    includes = [den.aspects.services.k3s];

    netbird-service = {host, ...}: {
      aoc = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    nixos = {
      config,
      pkgs,
      ...
    }: {
      cosmos = {
        system.impermanence.persist.directories = [dataDir];

        k8s = {
          images.gewis-aoc = pkgs.dockerTools.streamLayeredImage {
            name = "gewis-aoc";
            contents = [inputs.gewis-aoc.packages.${pkgs.stdenv.hostPlatform.system}.default];
            config = {
              Entrypoint = ["gewis-aoc"];
              ExposedPorts = {
                "${toString publicPort}/tcp" = {};
                "${toString adminPort}/tcp" = {};
              };
            };
          };

          applications.gewis-aoc = {
            templates.webApp.gewis-aoc = {
              image = config.cosmos.k8s.imageRefs.gewis-aoc;
              port = publicPort;
              hostnames = ["aoc.lvdar.nl"];
              runAs = {
                inherit uid;
                gid = uid;
              };
              volumes.data = {
                path = dataDir;
                mountPath = dataDir;
              };
              env = {
                AOC_PUBLIC_ADDR = "0.0.0.0:${toString publicPort}";
                AOC_ADMIN_ADDR = "0.0.0.0:${toString adminPort}";
                AOC_DATABASE = "${dataDir}/submissions.db";
                AOC_ACTIVITY_URL = "https://gewis.nl/en/activities";
                AOC_LEADERBOARD_URL = "https://gew.is/advent";
                RUST_LOG = "info";
              };
            };

            # Opened on the node's mesh address only, as the old exposedPorts did.
            resources.services.gewis-aoc-admin.spec = {
              type = "NodePort";
              externalTrafficPolicy = "Local";
              selector."app.kubernetes.io/name" = "gewis-aoc";
              ports.admin = {
                port = adminPort;
                targetPort = adminPort;
                nodePort = adminPort;
              };
            };
          };
        };
      };

      users = {
        users.gewis-aoc = {
          isSystemUser = true;
          inherit uid;
          group = "gewis-aoc";
        };
        groups.gewis-aoc.gid = uid;
      };
    };
  };
}
