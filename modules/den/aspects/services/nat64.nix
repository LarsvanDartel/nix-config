# services.nat64 — IPv4 for our IPv6-only devices at home: tayga, a fixed DNS address, and the routes to both, advertised to those devices alone.
{
  den,
  inputs,
  lib,
  ...
}: let
  inherit (import ../core/_networks.nix {inherit inputs lib;}) appPrefix homeDnsPrefix homePrefix6 nat64Prefix;

  interface = "nat64";
  pool4 = {
    address = "172.31.64.128";
    prefixLength = 25;
  };
  pool4Cidr = "${pool4.address}/${toString pool4.prefixLength}";

  # Link-local addresses of the devices that get the routes. Housemates' devices must never see them.
  clients = {
    voyager = "fe80::aa72:4dff:fe3c:d67e";
    telstar = "fe80::e65f:1ff:fe06:b366";
  };
in {
  # See docs/src/networking.md#ipv6-only-devices.
  den.aspects.services.nat64 = {
    includes = [den.aspects.services.unbound];

    nixos = {
      config,
      pkgs,
      ...
    }: let
      uplink = config.cosmos.networking.homeUplink;
    in {
      services.tayga = {
        enable = true;
        ipv4 = {
          router.address = "172.31.64.1";
          pool = pool4;
        };
        ipv6 = {
          router.address = "fd5c:9a1e:70:64::1";
          pool = let
            parts = lib.splitString "/" nat64Prefix;
          in {
            address = lib.head parts;
            prefixLength = lib.toInt (lib.last parts);
          };
        };
        settings = {
          tun-device = interface;
          ipv4-addr = "172.31.64.2";
          ipv6-addr = "fd5c:9a1e:70:64::2";
          # IPv4 senders may omit the UDP checksum; IPv6 forbids that.
          udp-cksum-mode = "calc";
        };
      };

      # Upstream leaves creating the device to network.target, which a switch does not restart.
      systemd.services.tayga = rec {
        requires = ["${interface}-netdev.service" "network-addresses-${interface}.service"];
        after = requires;
      };

      # unbound answers on every address; this one stays when KPN's prefix changes.
      networking.localCommands = ''
        ${pkgs.iproute2}/bin/ip -6 route replace local ${homeDnsPrefix} dev lo
      '';
      services.unbound.settings.server.access-control = ["${homePrefix6} allow"];

      # NAT64 is for home devices, and no way into the cluster or the mesh.
      networking.firewall = {
        extraCommands = ''
          iptables -w -t nat -D POSTROUTING -s ${pool4Cidr} -o ${uplink} -j MASQUERADE 2>/dev/null || true
          iptables -w -t nat -A POSTROUTING -s ${pool4Cidr} -o ${uplink} -j MASQUERADE

          iptables -w -N nat64-out 2>/dev/null || true
          iptables -w -F nat64-out
          iptables -w -D FORWARD -i ${interface} -j nat64-out 2>/dev/null || true
          iptables -w -I FORWARD 1 -i ${interface} -j nat64-out
          iptables -w -A nat64-out -d 10.0.0.0/8,100.64.0.0/10,172.16.0.0/12 -j REJECT

          ip6tables -w -N nat64-in 2>/dev/null || true
          ip6tables -w -F nat64-in
          ip6tables -w -D FORWARD -o ${interface} -j nat64-in 2>/dev/null || true
          ip6tables -w -I FORWARD 1 -o ${interface} -j nat64-in
          ip6tables -w -A nat64-in -s ${homePrefix6},fc00::/7 -j RETURN
          ip6tables -w -A nat64-in -j DROP
        '';
        extraStopCommands = ''
          iptables -w -t nat -D POSTROUTING -s ${pool4Cidr} -o ${uplink} -j MASQUERADE 2>/dev/null || true
          iptables -w -D FORWARD -i ${interface} -j nat64-out 2>/dev/null || true
          iptables -w -F nat64-out 2>/dev/null || true
          iptables -w -X nat64-out 2>/dev/null || true
          ip6tables -w -D FORWARD -o ${interface} -j nat64-in 2>/dev/null || true
          ip6tables -w -F nat64-in 2>/dev/null || true
          ip6tables -w -X nat64-in 2>/dev/null || true
        '';
      };

      # `clients` makes radvd send unicast to them only. Lifetime 0: the KPN Box stays the default router.
      services.radvd = {
        enable = true;
        config = ''
          interface ${uplink} {
            AdvSendAdvert on;
            AdvDefaultLifetime 0;
            MaxRtrAdvInterval 300;
            clients {
              ${lib.concatMapStringsSep "\n    " (a: "${a};") (lib.attrValues clients)}
            };
            ${lib.concatMapStringsSep "\n  " (prefix: "route ${prefix} { AdvRouteLifetime 1800; };") [nat64Prefix appPrefix homeDnsPrefix]}
          };
        '';
      };
    };
  };
}
