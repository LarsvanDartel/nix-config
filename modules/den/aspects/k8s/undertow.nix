# k8s.undertow — the Undertow co-op game, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;
  pinRev = import ./_pin-rev.nix;
  port = 3032;
  # The relay on gaia; hand-synced with services/undertow-turn.nix.
  turn = "turn:turn.lvdar.nl:3480";
in {
  # Only its commit: the repo's CI pushes the image tagged with it.
  tack.inputs.undertow = {
    url = "knot:did:plc:purgmveb25strpy4u2dgdbi2";
    type = "fetch";
    group = "own";
  };

  den.aspects.k8s.undertow = {
    includes = [den.aspects.services.k3s];

    netbird-service = {host, ...}: {
      undertow = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    nixos = {config, ...}: {
      cosmos.k8s = {
        ciImages.undertow = pinRev "undertow";

        secrets.undertow.undertow.data.TURN_SECRET = {
          key = "undertow/turn-secret";
          file = "common";
        };

        isolation.undertow.edge = [port];

        applications.undertow.templates.webApp.undertow = {
          image = config.cosmos.k8s.imageRefs.undertow;
          inherit port;
          hostnames = ["undertow.lvdar.nl"];
          env = {
            PORT = toString port;
            TURN_URLS = "${turn}?transport=udp,${turn}?transport=tcp";
          };
          envFrom = ["undertow"];
          # Play is a WebSocket held open; Envoy's 15 s default would cut it.
          requestTimeout = "0s";
        };
      };
    };
  };
}
