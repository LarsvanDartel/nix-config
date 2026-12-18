# k8s.typstnique — the typstnique app, on endeavour's k3s.
{
  den,
  inputs,
  ...
}: let
  edge = import ./_edge.nix;
  port = 3030;

  # The owner of the data on the host; pinned now that no NixOS module declares it.
  uid = 969;
  dataDir = "/var/lib/typstnique";
in {
  # Off all_follow: its wasm-bindgen-cli must match its Cargo.lock, so it builds on its own pins.
  tack.inputs.typstnique = {
    url = "github:LarsvanDartel/typstnique";
    exclude_follow = ["*"];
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

    nixos = {
      config,
      pkgs,
      ...
    }: let
      typstnique = inputs.typstnique.packages.${pkgs.stdenv.hostPlatform.system}.default;
    in {
      users = {
        users.typstnique = {
          isSystemUser = true;
          inherit uid;
          group = "typstnique";
        };
        groups.typstnique.gid = uid;
      };

      cosmos.k8s = {
        images.typstnique = pkgs.dockerTools.streamLayeredImage {
          name = "typstnique";
          contents = [typstnique pkgs.cacert];
          config = {
            Entrypoint = ["${typstnique}/bin/typstnique"];
            WorkingDir = dataDir;
            Env = [
              "LEPTOS_OUTPUT_NAME=typstnique"
              "LEPTOS_SITE_ROOT=${typstnique}/share/typstnique/site"
              "LEPTOS_SITE_PKG_DIR=pkg"
              "LEPTOS_SITE_ADDR=0.0.0.0:${toString port}"
              "LEPTOS_ENV=PROD"
              "DATABASE_URL=sqlite:${dataDir}/typstnique.db"
              "RUST_LOG=info,hyper=warn,sqlx=warn,tower=warn"
            ];
            ExposedPorts."${toString port}/tcp" = {};
          };
        };

        applications.typstnique.templates.webApp.typstnique = {
          image = config.cosmos.k8s.imageRefs.typstnique;
          inherit port;
          hostnames = ["typstnique.lvdar.nl"];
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
