# services.typstnique — the typstnique app, served behind gaia's netbird-proxy.
{inputs, ...}: let
  # services.typstnique.port and the netbird-service target.
  port = 3030;
in {
  # Off all_follow: its wasm-bindgen-cli must match its Cargo.lock, so it builds on its own pins.
  tack.inputs.typstnique = {
    url = "github:LarsvanDartel/typstnique";
    exclude_follow = ["*"];
    group = "own";
  };

  den.aspects.services.typstnique.netbird-service = {host, ...}: {
    typstnique = {
      bearerAuth.enable = false;
      targets = [
        {
          peer = host.name;
          inherit port;
        }
      ];
    };
  };

  den.aspects.services.typstnique.nixos = {...}: {
    imports = [inputs.typstnique.nixosModules.default];

    cosmos.system.impermanence.persist.directories = ["/var/lib/typstnique"];
    cosmos.services.netbird.client.exposedPorts = [port];

    services.typstnique = {
      enable = true;
      inherit port;
      # 0.0.0.0: edgeTerminated, traffic arrives from gaia's netbird-proxy.
      address = "0.0.0.0";
    };
  };
}
