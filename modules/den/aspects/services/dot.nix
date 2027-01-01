# services.dot — DNS over TLS to the host's unbound, for the phone's Private DNS on any network: .edge on gaia, .tunnel on endeavour.
{
  den,
  inputs,
  ...
}: let
  inherit (import ../core/_networks.nix {inherit inputs;}) appAddress;

  # Hard to guess, which keeps strangers off an otherwise open resolver. Its DNS records are made
  # by hand; see docs/src/networking.md#encrypted-dns-for-the-phone.
  domain = "${inputs.nix-secrets.dot-name}.lvdar.nl";
  port = 853;
  cert = "/var/lib/acme/lvdar.nl";

  server = addresses: {
    networking.firewall.allowedTCPPorts = [port];
    security.acme.certs."lvdar.nl".reloadServices = ["nginx.service"];

    # Any other server name goes to a closed port.
    services.nginx.streamConfig = ''
      map $ssl_server_name $dot_upstream {
        ${domain} 127.0.0.1:53;
        default 127.0.0.1:1;
      }

      server {
        ${builtins.concatStringsSep "\n  " (map (a: "listen ${a}:${toString port} ssl;") addresses)}
        ssl_certificate ${cert}/fullchain.pem;
        ssl_certificate_key ${cert}/key.pem;
        proxy_pass $dot_upstream;
      }
    '';
  };
in {
  den.aspects.services.dot.edge = {
    includes = with den.aspects.services; [nginx unbound];
    nixos = server ["0.0.0.0" "[::]"];
  };

  den.aspects.services.dot.tunnel = {
    includes = with den.aspects.services; [nginx unbound edge-tunnel.client];
    nixos = {
      imports = [(server ["[${appAddress domain}]"])];
      cosmos.networking.edgePorts.tcp = [port];
    };
  };
}
