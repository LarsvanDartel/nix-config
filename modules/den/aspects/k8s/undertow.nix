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

    tls-passthrough = {host, ...}: edge.passthrough host ["undertow.lvdar.nl"];

    nixos = {config, ...}: {
      cosmos.k8s = {
        ciImages.undertow = pinRev "undertow";

        secrets.undertow.undertow.data.TURN_SECRET = {
          key = "undertow/turn-secret";
          file = "common";
        };

        isolation.undertow.edge = [8443];
        tls.undertow.undertow.upstreams."undertow.lvdar.nl" = port;

        applications.undertow.templates.webApp.undertow = {
          image = config.cosmos.k8s.imageRefs.undertow;
          inherit port;
          env = {
            PORT = toString port;
            TURN_URLS = "${turn}?transport=udp,${turn}?transport=tcp";
          };
          envFrom = ["undertow"];
        };
      };
    };
  };
}
