# core.networking — base networking + the nameservers option.
{inputs, ...}: let
  inherit (import ./_networks.nix {inherit inputs;}) homePrefix6;
in {
  den.aspects.core.networking.nixos = {
    config,
    lib,
    ...
  }: let
    inherit (lib.options) mkOption;
    inherit (lib.types) bool listOf nullOr str;

    cfg = config.cosmos.networking;
  in {
    options.cosmos.networking = {
      nameservers = mkOption {
        type = listOf str;
        default = ["2620:fe::fe" "9.9.9.9"];
        description = "Global DNS nameservers; a host running unbound resolves through its loopback resolver instead.";
      };

      homeUplink = mkOption {
        type = nullOr str;
        default = null;
        example = "eno1";
        description = ''
          Interface on the home LAN; new IPv6 connections from outside the home
          are dropped on it. Every host there has a global IPv6 address, and
          ports opened for the LAN are open on all interfaces.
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
      nameservers = lib.mkDefault cfg.nameservers;

      # RETURN hands over to the ordinary rules. UDP 51820 is NetBird, whose peers connect from anywhere.
      firewall = {
        enable = true;
        extraCommands = lib.mkIf (cfg.homeUplink != null) ''
          ip6tables -w -N home-inbound 2>/dev/null || true
          ip6tables -w -F home-inbound
          ip6tables -w -D INPUT -i ${cfg.homeUplink} -j home-inbound 2>/dev/null || true
          ip6tables -w -I INPUT 1 -i ${cfg.homeUplink} -j home-inbound
          ip6tables -w -A home-inbound -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
          ip6tables -w -A home-inbound -p ipv6-icmp -j RETURN
          ip6tables -w -A home-inbound -p udp --dport 51820 -j RETURN
          ip6tables -w -A home-inbound -s fc00::/7,fe80::/10,${homePrefix6} -j RETURN
          ip6tables -w -A home-inbound -j DROP
        '';
        extraStopCommands = lib.mkIf (cfg.homeUplink != null) ''
          ip6tables -w -D INPUT -i ${cfg.homeUplink} -j home-inbound 2>/dev/null || true
          ip6tables -w -F home-inbound 2>/dev/null || true
          ip6tables -w -X home-inbound 2>/dev/null || true
        '';
      };
    };
  };
}
