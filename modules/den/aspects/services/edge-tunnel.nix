# services.edge-tunnel — WireGuard tunnel that brings gaia's public app prefix to endeavour: .server on gaia, .client on endeavour.
{inputs, ...}: let
  inherit (import ../core/_networks.nix {inherit inputs;}) appPrefix edgeKeys gaiaAddress6 homePrefix6;

  interface = "wg-edge";
  # 51820 is NetBird's.
  listenPort = 51821;
  # The routing table for replies from app addresses, and its rule's priority, ahead of NetBird's 105.
  table = "5443";
  rule = "from ${appPrefix} lookup ${table} priority 100";

  key = {config, ...}: {
    sops.secrets."wireguard/edge" = {
      generate = {
        rule = "script";
        script = "wg genkey";
      };
      restartUnits = ["wireguard-${interface}.service"];
    };
    networking.wireguard.interfaces.${interface}.privateKeyFile = config.sops.secrets."wireguard/edge".path;
    # Its IPv4 link-local address would count as being online.
    networking.dhcpcd.denyInterfaces = [interface];
  };
in {
  # Not NetBird: that carries no public prefix to a peer. See docs/src/networking.md#the-edge-tunnel.
  den.aspects.services.edge-tunnel.server.nixos = {
    imports = [key];

    boot.kernel.sysctl."net.ipv6.conf.all.forwarding" = 1;

    networking = {
      firewall.allowedUDPPorts = [listenPort];
      wireguard.interfaces.${interface} = {
        inherit listenPort;
        mtu = 1420;
        peers = [
          {
            name = "endeavour";
            publicKey = edgeKeys.endeavour;
            allowedIPs = [appPrefix];
          }
        ];
      };
    };
  };

  den.aspects.services.edge-tunnel.client.nixos = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (lib.options) mkOption;
    inherit (lib.types) listOf port;

    cfg = config.cosmos.networking.edgePorts;
    ip = "${pkgs.iproute2}/bin/ip -6";

    accept = protocol: ports:
      lib.concatMapStrings (p: ''
        ip6tables -w -A edge-inbound -d ${appPrefix} -p ${protocol} --dport ${toString p} -j ACCEPT
      '')
      ports;
  in {
    imports = [key];

    options.cosmos.networking.edgePorts = {
      tcp = mkOption {
        type = listOf port;
        default = [];
        description = "TCP ports of the public app addresses, besides 80 and 443, that the internet may reach.";
      };
      udp = mkOption {
        type = listOf port;
        default = [];
        description = "The same as tcp, for UDP.";
      };
    };

    config = {
      # Listeners on app addresses must start while the tunnel is down.
      boot.kernel.sysctl."net.ipv6.ip_nonlocal_bind" = 1;

      networking.wireguard.interfaces.${interface} = {
        mtu = 1420;
        allowedIPsAsRoutes = false;
        peers = [
          {
            name = "gaia";
            publicKey = edgeKeys.gaia;
            endpoint = "[${gaiaAddress6}]:${toString listenPort}";
            allowedIPs = ["::/0"];
            persistentKeepalive = 25;
          }
        ];

        # throw: devices at home reach app addresses directly and must be answered directly.
        postSetup = ''
          ${ip} route replace local ${appPrefix} dev lo
          ${ip} route replace throw ${homePrefix6} table ${table}
          ${ip} route replace throw fc00::/7 table ${table}
          ${ip} route replace default dev ${interface} table ${table}
          ${ip} rule del ${rule} 2>/dev/null || true
          ${ip} rule add ${rule}
        '';
        postShutdown = ''
          ${ip} rule del ${rule} || true
          ${ip} route flush table ${table} || true
          ${ip} route del local ${appPrefix} dev lo || true
        '';
      };

      # Everything listening on all interfaces (sshd, Prometheus, Grafana) would otherwise be public on every app address.
      networking.firewall = {
        extraCommands = ''
          ip6tables -w -N edge-inbound 2>/dev/null || true
          ip6tables -w -F edge-inbound
          ip6tables -w -D INPUT -i ${interface} -j edge-inbound 2>/dev/null || true
          ip6tables -w -I INPUT 1 -i ${interface} -j edge-inbound
          ip6tables -w -A edge-inbound -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
          ip6tables -w -A edge-inbound -p ipv6-icmp -j RETURN
          ${accept "tcp" ([80 443] ++ cfg.tcp)}
          ${accept "udp" cfg.udp}
          ip6tables -w -A edge-inbound -j DROP
        '';
        extraStopCommands = ''
          ip6tables -w -D INPUT -i ${interface} -j edge-inbound 2>/dev/null || true
          ip6tables -w -F edge-inbound 2>/dev/null || true
          ip6tables -w -X edge-inbound 2>/dev/null || true
        '';
      };
    };
  };
}
