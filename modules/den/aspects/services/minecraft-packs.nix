# services.minecraft.packs — packs.lvdar.nl, serving every packwiz pack in the modpacks input to players' installers.
{
  den,
  inputs,
  ...
}: let
  defaultPort = 8089;
in {
  # The packwiz packs (pkgs.modpacks.<pack>), released apart from the fleet. HTTPS (the knot: shorturl),
  # not git@knot: keyless builds (spindle CI) have no SSH credential.
  tack.inputs.modpacks = {
    url = "knot:did:plc:lz6wnhglzbatsbxadexhf3bx";
    group = "own";
  };

  nixpkgs.overlays = [inputs.modpacks.overlays.default];

  den.aspects.services.minecraft.packs = {
    includes = [den.aspects.services.nginx den.aspects.services.netbird.client];

    # Open: packwiz-installer cannot follow an IdP redirect, and a pack holds
    # nothing beyond public mod URLs and configs.
    netbird-service = {host, ...}: {
      minecraft-packs = {
        # Baked into every instance zip (`baseUrl` in the modpacks flake): changing it strands them.
        domain = "packs.lvdar.nl";
        bearerAuth.enable = false;
        targets = [
          {
            peer = host.name;
            port = defaultPort;
          }
        ];
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.types) port;

      cfg = config.cosmos.services.minecraft.packs;

      # The deployed input, not the knot, so players sync exactly the revision the servers run.
      root = pkgs.linkFarm "minecraft-packs" (lib.mapAttrs (_: p: p.src) pkgs.modpacks);
    in {
      options.cosmos.services.minecraft.packs.port = mkOption {
        type = port;
        default = defaultPort;
      };

      config = {
        cosmos.services.netbird.client.exposedPorts = [cfg.port];

        services.nginx.virtualHosts.minecraft-packs = {
          listen = [
            {
              addr = "0.0.0.0";
              inherit (cfg) port;
            }
          ];
          inherit root;

          # Store paths all have mtime 1970, so Last-Modified and the mtime ETag survive a pack
          # update: a conditional request would 304 and keep the old index. Always send it.
          extraConfig = ''
            ${config.cosmos.services.netbird.client.proxyRealIp}
            etag off;
            if_modified_since off;
            add_header Cache-Control "no-cache";
          '';
        };
      };
    };
  };
}
