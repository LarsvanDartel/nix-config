# k8s.minecraft-packs — packs.lvdar.nl, serving every packwiz pack in the modpacks input to players' installers, on endeavour's k3s.
{
  den,
  inputs,
  ...
}: let
  edge = import ./_edge.nix;
  pinRev = import ./_pin-rev.nix;
  # The image's static-web-server port (modpacks' nix/image.nix).
  port = 8080;
in {
  # The packwiz packs (pkgs.modpacks.<pack>), released apart from the fleet. HTTPS (the knot: shorturl),
  # not git@knot: keyless builds (spindle CI) have no SSH credential.
  tack.inputs.modpacks = {
    url = "knot:did:plc:lz6wnhglzbatsbxadexhf3bx";
    group = "own";
  };

  nixpkgs.overlays = [inputs.modpacks.overlays.default];

  den.aspects.k8s.minecraft-packs = {
    includes = [den.aspects.services.k3s];

    # Open: packwiz-installer cannot follow an IdP redirect, and a pack holds
    # nothing beyond public mod URLs and configs.
    netbird-service = {host, ...}: {
      minecraft-packs = {
        # Baked into every instance zip (`baseUrl` in the modpacks flake): changing it strands them.
        domain = "packs.lvdar.nl";
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    nixos = {config, ...}: {
      cosmos.k8s = {
        # Tagged with the pinned modpacks commit, so players sync exactly the revision the servers run.
        ciImages.minecraft-packs = pinRev "modpacks";

        isolation.minecraft-packs.edge = [port];

        applications.minecraft-packs.templates.webApp.minecraft-packs = {
          image = config.cosmos.k8s.imageRefs.minecraft-packs;
          inherit port;
          hostnames = ["packs.lvdar.nl"];
        };
      };
    };
  };
}
