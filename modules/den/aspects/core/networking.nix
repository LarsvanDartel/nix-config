# core.networking — base networking + the nameservers option.
{...}: {
  den.aspects.core.networking.nixos = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (lib.options) mkOption;
    inherit (lib.types) bool listOf str;

    cfg = config.cosmos.networking;
  in {
    options.cosmos.networking = {
      nameservers = mkOption {
        type = listOf str;
        default = ["9.9.9.9"];
        description = "Global DNS nameservers; a host running unbound resolves through its loopback resolver instead.";
      };

      lanOnlyIPv6 = mkOption {
        type = bool;
        default = false;
        description = ''
          Whether to use IPv6 on the LAN and Thread only, never to the internet.
          The Cloudflare tokens (acme, ddns) are bound to the host's IPv4
          address, so their API calls fail when they leave over IPv6.
        '';
      };

      edgeTerminated = mkOption {
        type = bool;
        default = false;
        description = ''
          Whether TLS for this host's published services is terminated at the
          network edge rather than here.

          False is the Pangolin arrangement: gaia relays raw TCP and each
          service's `<name>.lvdar.nl` vhost terminates locally with the
          `*.lvdar.nl` wildcard. True is the NetBird one: netbird-proxy
          terminates on gaia and forwards over the mesh to each app's own port,
          so those vhosts are dropped entirely.

          Declared here, in an aspect every host gets through roles.default, so
          the service aspects can read it without depending on nginx or netbird
          being present.

          Only the *public* vhosts are affected. The localhost bridges in
          arr/default.nix are local plumbing into the VPN namespace and are
          unrelated, as is services.acme — kanidm reads the wildcard pem files
          directly for its own listener.
        '';
      };
    };

    config.networking = {
      enableIPv6 = true;
      firewall.enable = true;
      nameservers = lib.mkDefault cfg.nameservers;
      # Metric 1 beats the default route dhcpcd takes from router advertisements (metric 1000 and up).
      localCommands = lib.mkIf cfg.lanOnlyIPv6 ''
        ${pkgs.iproute2}/bin/ip -6 route replace unreachable default metric 1
      '';
    };
  };
}
