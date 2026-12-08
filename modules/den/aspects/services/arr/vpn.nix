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
      inherit (lib.types) nullOr path listOf str port;
      inherit (lib.lists) optional;
      inherit (lib.meta) getExe;

      cfg = config.cosmos.services.arr.vpn;
    in {
      imports = [inputs.vpn-confinement.nixosModules.default];

      options.cosmos.services.arr.vpn = {
        name = mkOption {
          type = str;
          default = "wg";
        };
        configFile = mkOption {
          type = nullOr path;
          default = null;
        };
        postUp = mkOption {
          type = str;
          default = "";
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
        openTcpPorts = mkOption {
          type = listOf port;
          default = [];
        };
        openUdpPorts = mkOption {
          type = listOf port;
          default = [];
        };
      };

      config = {
        assertions = [
          {
            assertion = cfg.configFile != null;
            message = "The arr.vpn feature requires cosmos.services.arr.vpn.configFile to be set.";
          }
        ];

        vpnNamespaces.${cfg.name} = {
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
          wireguardConfigFile = cfg.configFile;
        };

        systemd.services.arr.postStart = cfg.postUp;

        # vpn-confinement's InaccessiblePaths=/run/nscd fails a confined unit's start while resolvconf's
        # nscd restart has removed the directory; keep it across restarts.
        systemd.services.nscd.serviceConfig.RuntimeDirectoryPreserve = "restart";

        # VPN-Confinement's 5×1s endpoint ping is too short at boot, and a failed arr-up takes the clients down
        # (BindsTo); Type=oneshot forbids Restart=, so wait for the endpoint first.
        systemd.services.arr.serviceConfig.ExecStartPre = [
          (getExe (pkgs.writeShellApplication {
            name = "arr-wait-for-endpoint";
            runtimeInputs = with pkgs; [gnugrep gnused iputils];
            text = ''
              endpoint="$(grep -iE '^[[:space:]]*Endpoint[[:space:]]*=' ${cfg.configFile} \
                | head -n1 | sed -E 's/.*=[[:space:]]*//; s/[[:space:]]*$//')"
              # Strip the port; bracketed for IPv6, bare otherwise.
              host="$(sed -E 's/^\[(.*)\]:[0-9]+$/\1/; s/^([^]]*):[0-9]+$/\1/' <<<"$endpoint")"

              if [ -z "$host" ]; then
                echo "arr: no Endpoint in the wireguard config; leaving the wait to vpn-up" >&2
                exit 0
              fi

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
