# services.arr.vpn — WireGuard network namespace confining the download clients' internet access.
{
  den,
  inputs,
  ...
}: {
  tack.inputs.vpn-confinement = {
    url = "github:Maroka-chan/VPN-Confinement";
    group = "services";
  };

  den.aspects.services.arr.vpn = {
    includes = [den.aspects.services.arr];
    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      inherit (lib.options) mkEnableOption mkOption;
      inherit (lib.modules) mkIf;
      inherit (lib.types) nullOr listOf str port;
      inherit (lib.lists) optional;
      inherit (lib.meta) getExe;

      cfg = config.cosmos.services.arr.vpn;
      inherit (cfg) name;

      # No PrivateKey: the store is world-readable, so postStart sets it from sops.
      configFile = pkgs.writeText "${name}.conf" ''
        [Interface]
        Address = ${cfg.address}
        DNS = ${cfg.dns}

        [Peer]
        PublicKey = ${cfg.peer.publicKey}
        AllowedIPs = 0.0.0.0/0, ::/0
        Endpoint = ${cfg.peer.endpoint}
      '';

      setPrivateKey = pkgs.writeShellApplication {
        name = "${name}-postup";
        runtimeInputs = with pkgs; [wireguard-tools iproute2];
        text = ''
          ip netns exec ${name} wg set ${name}0 private-key <(cat ${config.sops.secrets.${cfg.privateKeySecret}.path})
        '';
      };
    in {
      imports = [inputs.vpn-confinement.nixosModules.default];

      options.cosmos.services.arr.vpn = {
        name = mkOption {
          type = str;
          default = "arr";
          readOnly = true;
          description = "Namespace name; vpn-confinement also names the bridge `<name>-br` and the unit `<name>`.";
        };
        address = mkOption {
          type = str;
          example = "10.2.0.2/32";
        };
        dns = mkOption {
          type = str;
          example = "10.2.0.1";
        };
        peer = {
          publicKey = mkOption {type = str;};
          endpoint = mkOption {
            type = str;
            example = "103.69.224.4:51820";
          };
        };
        privateKeySecret = mkOption {
          type = str;
          default = "keys/proton/private-key";
          description = "sops key holding the WireGuard private key.";
        };
        accessibleFrom = mkOption {
          type = listOf str;
          default = [];
        };
        vpnTestService = {
          enable = mkEnableOption "the vpn test service";
          port = mkOption {
            type = nullOr port;
            default = null;
          };
        };
      };

      config = {
        sops.secrets.${cfg.privateKeySecret} = {};

        # vpn-confinement runs ip netns add/exec, iptables and wg under the ip profile.
        security.apparmor.includes."local/ip" = ''
          mount options=(rw, rprivate) -> @{run}/netns/,
          @{bin}/xtables-nft-multi rPUx,
          @{bin}/wg rPUx,
        '';

        # The namespace's veth/bridge have static addressing.
        networking.dhcpcd.denyInterfaces = ["${name}-br"];

        vpnNamespaces.${name} = {
          enable = true;
          vpn.allowedTCPPorts = optional (cfg.vpnTestService.port != null) cfg.vpnTestService.port;
          # Sources not listed here get replies via the tunnel, so their requests time out silently.
          allowedIngress =
            [
              "192.168.1.0/24"
              "192.168.0.0/24"
              "127.0.0.1"
              "100.64.0.0/10"
            ]
            ++ cfg.accessibleFrom;
          wireguardConfigFile = configFile;
        };

        systemd.services.arr.postStart = getExe setPrivateKey;

        # vpn-confinement's InaccessiblePaths=/run/nscd fails a confined unit's start while resolvconf's
        # nscd restart has removed the directory; keep it across restarts.
        systemd.services.nscd.serviceConfig.RuntimeDirectoryPreserve = "restart";

        # VPN-Confinement's 5×1s endpoint ping is too short at boot, and a failed arr-up takes the clients down
        # (BindsTo); Type=oneshot forbids Restart=, so wait for the endpoint first.
        systemd.services.arr.serviceConfig.ExecStartPre = [
          (getExe (pkgs.writeShellApplication {
            name = "arr-wait-for-endpoint";
            runtimeInputs = with pkgs; [gnused iputils];
            text = ''
              # Strip the port; bracketed for IPv6, bare otherwise.
              host="$(sed -E 's/^\[(.*)\]:[0-9]+$/\1/; s/^([^]]*):[0-9]+$/\1/' <<<${lib.escapeShellArg cfg.peer.endpoint})"

              echo -n "arr: waiting for wireguard endpoint '$host'"
              for _ in $(seq 1 120); do
                if ping -c 1 -W 1 "$host" >/dev/null 2>&1; then
                  echo " reachable"
                  exit 0
                fi
                echo -n .
                sleep 1
              done

              # Not fatal: ICMP may be dropped while the network is up, and vpn-up still checks.
              echo
              echo "arr: endpoint '$host' still unreachable after 120s; continuing anyway" >&2
            '';
          }))
        ];

        systemd.services.vpn-test-service = mkIf cfg.vpnTestService.enable {
          enable = true;
          vpnConfinement = {
            enable = true;
            vpnNamespace = cfg.name;
          };
          script = let
            vpn-test = pkgs.writeShellApplication {
              name = "vpn-test";
              runtimeInputs = with pkgs; [util-linux unixtools.ping coreutils curl bash libressl netcat-gnu openresolv dig];
              text =
                ''
                  cd "$(mktemp -d)"
                  dig google.com
                  echo "/etc/resolv.conf contains:"
                  cat /etc/resolv.conf
                  echo "resolvconf output:"
                  resolvconf -l
                  echo ""
                  echo "Getting IP:"
                  curl -s ipinfo.io
                  echo -ne "DNS leak test:"
                  curl -s https://raw.githubusercontent.com/macvk/dnsleaktest/b03ab54d574adbe322ca48cbcb0523be720ad38d/dnsleaktest.sh -o dnsleaktest.sh
                  chmod +x dnsleaktest.sh
                  ./dnsleaktest.sh
                ''
                + (
                  if cfg.vpnTestService.port != null
                  then ''
                    echo "starting netcat on port ${toString cfg.vpnTestService.port}:"
                    nc -vnlp ${toString cfg.vpnTestService.port}
                  ''
                  else ""
                );
            };
          in "${vpn-test}/bin/vpn-test";
        };
      };
    };
  };
}
