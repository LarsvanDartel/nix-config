# k8s.minecraft-packs — packs.lvdar.nl, serving every packwiz pack in the modpacks input to players' installers, on endeavour's k3s.
{
  den,
  inputs,
  ...
}: let
  edge = import ./_edge.nix;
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

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      # The deployed input, not the knot, so players sync exactly the revision the servers run.
      # Copied, not linked: static-web-server refuses a symlink that resolves outside its root.
      root = pkgs.runCommand "minecraft-packs" {} ''
        mkdir $out
        ${lib.concatStringsSep "\n" (lib.mapAttrsToList (name: p: "cp -r --no-preserve=mode ${p.src} $out/${name}") pkgs.modpacks)}
      '';
    in {
      cosmos.k8s = {
        images.minecraft-packs = pkgs.dockerTools.streamLayeredImage {
          name = "minecraft-packs";
          contents = [pkgs.static-web-server root];
          config = {
            # Store paths all have mtime 1970, so Last-Modified and the mtime ETag survive a pack
            # update: a conditional request would 304 and keep the old index. Always send it.
            Entrypoint = [
              (lib.getExe pkgs.static-web-server)
              "--root"
              "${root}"
              "--port"
              (toString port)
              "--cache-control-headers"
              "false"
              "--compression"
              "false"
            ];
            ExposedPorts."${toString port}/tcp" = {};
          };
        };

        applications.minecraft-packs.templates.webApp.minecraft-packs = {
          image = config.cosmos.k8s.imageRefs.minecraft-packs;
          inherit port;
          hostnames = ["packs.lvdar.nl"];
        };
      };
    };
  };
}
