# services.own-network — the user's room as a network of its own behind endeavour's eno2: routing, addresses, firewall and mDNS.
{
  den,
  inputs,
  lib,
  ...
}: let
  inherit (import ../core/_networks.nix {inherit inputs lib;}) homeDnsPrefix nat64Pool4 nat64Prefix ownPrefix4;

  interface = "own";
  port = "eno2";
  address4 = "192.168.20.1";
  address6 = "fd5c:9a1e:70:20::1";
  # ownPrefix4 as NAT64 spells it.
  ownThroughNat64 = "64:ff9b:1::c0a8:1400/120";

  # endeavour's second foot in the house network, reserved in the KPN Box: a macvlan pod cannot be
  # reached over its parent eno1, only over a sibling.
  house = {
    interface = "house0";
    address = "192.168.2.106";
    mac = "02:00:c0:a8:02:6a";
    # The home-assistant and music-assistant pods.
    pods = ["192.168.2.104" "192.168.2.105"];
  };
in {
  # See docs/src/networking.md#our-own-network.
  den.aspects.services.own-network = {
    includes = [den.aspects.services.nat64];

    nixos = {
      config,
      pkgs,
      ...
    }: let
      uplink = config.cosmos.networking.homeUplink;
      ip = "${pkgs.iproute2}/bin/ip";
    in {
      networking = {
        bridges.${interface}.interfaces = [port];
        interfaces.${interface} = {
          # Only for the delegated prefix; see dhcpcd below.
          useDHCP = true;
          ipv4.addresses = [
            {
              address = address4;
              prefixLength = 24;
            }
          ];
          ipv6.addresses = [
            {
              address = address6;
              prefixLength = 64;
            }
          ];
        };
        macvlans.${house.interface} = {
          interface = uplink;
          mode = "bridge";
        };

        dhcpcd = {
          denyInterfaces = [house.interface "${interface}-up"];
          extraConfig = ''
            interface ${interface}
              noipv4
              noipv6rs

            interface ${uplink}
              ia_pd 1 ${interface}/1/64/1
          '';
        };
      };
      # Its DUID: with a new one on every boot, the KPN Box would delegate another prefix each time.
      cosmos.system.impermanence.persist.directories = [
        {
          directory = "/var/lib/dhcpcd";
          user = "dhcpcd";
          group = "dhcpcd";
        }
      ];

      systemd.services = {
        # The dummy port keeps the bridge up without a cable: Kea, radvd and dhcpcd skip one that is down.
        "${interface}-netdev".postStart = ''
          ${ip} link add ${interface}-up type dummy 2>/dev/null || true
          ${ip} link set ${interface}-up master ${interface} up
          ${ip} link set ${interface} down
          ${ip} link set ${interface} address 02:00:c0:a8:14:01 up
        '';
        # Started earlier, it cannot delegate to the bridge and does not try again.
        dhcpcd = rec {
          wants = ["network-addresses-${interface}.service"];
          after = wants;
        };
        # network.target would pull the interfaces in, but a switch does not restart that.
        kea-dhcp4-server = rec {
          wants = ["network-addresses-${interface}.service"];
          after = wants;
        };
        avahi-daemon = rec {
          wants = ["network-addresses-${interface}.service" "${house.interface}-netdev.service"];
          after = wants;
        };
        # arp_ignore: otherwise it also answers for eno1's address, and the house's traffic moves here.
        "${house.interface}-netdev".postStart = ''
          echo 1 > /proc/sys/net/ipv4/conf/${house.interface}/arp_ignore
          echo 2 > /proc/sys/net/ipv4/conf/${house.interface}/arp_announce
          ${ip} link set ${house.interface} down
          ${ip} link set ${house.interface} address ${house.mac} up
          ${ip} address add ${house.address}/24 dev ${house.interface} noprefixroute
          ${lib.concatMapStringsSep "\n" (pod: "${ip} route replace ${pod}/32 dev ${house.interface} src ${house.address}") house.pods}
        '';
      };

      # `::/64` announces every prefix on the bridge, the delegated one included.
      services.radvd = {
        enable = true;
        config = ''
          interface ${interface} {
            AdvSendAdvert on;
            MaxRtrAdvInterval 300;
            prefix ::/64 { };
            RDNSS ${lib.removeSuffix "/64" homeDnsPrefix}53 { };
            nat64prefix ${nat64Prefix} { };
          };
        '';
      };

      services.kea.dhcp4 = {
        enable = true;
        settings = {
          interfaces-config.interfaces = [interface];
          lease-database = {
            type = "memfile";
            persist = true;
            name = "/var/lib/kea/dhcp4.leases";
          };
          valid-lifetime = 43200;
          subnet4 = [
            {
              id = 1;
              subnet = ownPrefix4;
              inherit interface;
              pools = [{pool = "192.168.20.150 - 192.168.20.250";}];
              option-data = [
                {
                  name = "routers";
                  data = address4;
                }
                {
                  name = "domain-name-servers";
                  data = address4;
                }
                # Devices that ask for this option go without IPv4; the others get a lease.
                {
                  name = "v6-only-preferred";
                  data = "1800";
                }
              ];
            }
          ];
        };
      };

      # Between the bridge and house0, not eno1: there it would miss the pods' announcements.
      services.avahi = {
        enable = true;
        openFirewall = false;
        settings = {
          server.allow-interfaces = [interface house.interface];
          reflector.enable-reflector = true;
        };
      };

      networking.firewall = {
        interfaces = {
          ${interface} = {
            allowedTCPPorts = [53];
            allowedUDPPorts = [53 67 5353];
          };
          ${house.interface}.allowedUDPPorts = [5353];
        };

        # Out to the house and the internet, never in. Bridged frames pass FORWARD too, hence own to own.
        # The raw rule keeps the room out of the pod and service ranges, ahead of kube-proxy and Cilium.
        extraCommands = ''
          iptables -w -t raw -D PREROUTING -i ${interface} -d 10.0.0.0/8 -j DROP 2>/dev/null || true
          iptables -w -t raw -I PREROUTING 1 -i ${interface} -d 10.0.0.0/8 -j DROP

          ${lib.concatMapStrings (source:
            lib.concatMapStrings (out: ''
              iptables -w -t nat -D POSTROUTING -s ${source} -o ${out} -j MASQUERADE 2>/dev/null || true
              iptables -w -t nat -A POSTROUTING -s ${source} -o ${out} -j MASQUERADE
            '') [uplink house.interface]) [ownPrefix4 nat64Pool4]}

          for t in iptables ip6tables; do
            $t -w -N own-out 2>/dev/null || true
            $t -w -F own-out
            $t -w -D FORWARD -i ${interface} -j own-out 2>/dev/null || true
            $t -w -I FORWARD 1 -i ${interface} -j own-out
            $t -w -A own-out -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
            $t -w -A own-out -m conntrack --ctstate DNAT -j RETURN
            for out in ${interface} ${uplink} ${house.interface} nat64; do
              $t -w -A own-out -o $out -j RETURN
            done
            $t -w -A own-out -j REJECT

            $t -w -N own-in 2>/dev/null || true
            $t -w -F own-in
            $t -w -D FORWARD -o ${interface} -j own-in 2>/dev/null || true
            $t -w -I FORWARD 1 -o ${interface} -j own-in
            $t -w -A own-in -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
            for in in ${interface} nat64 lxc+; do
              $t -w -A own-in -i $in -j RETURN
            done
            $t -w -A own-in -j DROP
          done

          ip6tables -w -D FORWARD ! -i ${interface} -d ${ownThroughNat64} -j DROP 2>/dev/null || true
          ip6tables -w -I FORWARD 1 ! -i ${interface} -d ${ownThroughNat64} -j DROP
        '';
        extraStopCommands = ''
          iptables -w -t raw -D PREROUTING -i ${interface} -d 10.0.0.0/8 -j DROP 2>/dev/null || true
          ${lib.concatMapStrings (source:
            lib.concatMapStrings (out: ''
              iptables -w -t nat -D POSTROUTING -s ${source} -o ${out} -j MASQUERADE 2>/dev/null || true
            '') [uplink house.interface]) [ownPrefix4 nat64Pool4]}
          ip6tables -w -D FORWARD ! -i ${interface} -d ${ownThroughNat64} -j DROP 2>/dev/null || true
          for t in iptables ip6tables; do
            $t -w -D FORWARD -i ${interface} -j own-out 2>/dev/null || true
            $t -w -D FORWARD -o ${interface} -j own-in 2>/dev/null || true
            for chain in own-out own-in; do
              $t -w -F $chain 2>/dev/null || true
              $t -w -X $chain 2>/dev/null || true
            done
          done
        '';
      };
    };
  };
}
