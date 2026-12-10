# services.campus-dns — on a TU/e network, resolves through a local unbound that forwards to the fleet's resolvers.
{den, ...}: let
  fleet = map (name: den.hosts.x86_64-linux.${name}.meshAddress) ["endeavour" "gaia"];
in {
  den.aspects.services.campus-dns = {
    includes = [den.aspects.services.netbird.client];

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.types) port listOf str;

      cfg = config.cosmos.services.campus-dns;
      unbound = config.services.unbound;
      dropin = "/run/systemd/resolved.conf.d/campus-dns.conf";

      # Runs on every NetworkManager event; see docs/src/notes/services-campus-dns.md#the-gate.
      gate = pkgs.writeShellScript "campus-dns-gate" ''
        route="$(${pkgs.iproute2}/bin/ip -4 route get ${cfg.probe} 2>/dev/null || true)"
        case "$route" in
          *" dev eduVPN "*) on=false ;;
          *" src 131.155."*) on=true ;;
          *) on=false ;;
        esac

        if $on; then
          want="$(printf '[Resolve]\nDNS=127.0.0.1:%s\nDomains=~.' ${toString cfg.port})"
          [ "$(cat ${dropin} 2>/dev/null)" = "$want" ] && exit 0
          mkdir -p ${builtins.dirOf dropin}
          printf '%s\n' "$want" >${dropin}
        else
          [ -e ${dropin} ] || exit 0
          rm ${dropin}
        fi
        exec ${config.systemd.package}/bin/systemctl reload systemd-resolved.service
      '';
    in {
      options.cosmos.services.campus-dns = {
        port = mkOption {
          type = port;
          default = 5335;
          description = "Loopback port of the local forwarder; resolved's stub keeps :53.";
        };

        probe = mkOption {
          type = str;
          default = "131.155.74.68";
          description = ''
            A TU/e address. The host counts as on campus when its route there
            leaves from a 131.155.0.0/16 source rather than through eduVPN.
          '';
        };

        campusDomains = mkOption {
          type = listOf str;
          default = ["tue.nl"];
          description = ''
            Zones still asked of TU/e's own resolvers, from the campus address,
            for answers TU/e gives only to campus sources.
          '';
        };

        campusResolvers = mkOption {
          type = listOf str;
          default = ["131.155.3.3" "131.155.2.3"];
          description = "TU/e's resolvers, as its campus DHCP hands them out.";
        };
      };

      config = {
        assertions = [
          {
            assertion = config.networking.networkmanager.enable && config.services.resolved.enable;
            message = "services.campus-dns switches resolved from a NetworkManager dispatcher script.";
          }
        ];

        networking.networkmanager.dispatcherScripts = [{source = gate;}];

        cosmos.system.impermanence.persist.directories = [
          {
            directory = unbound.stateDir;
            inherit (unbound) user group;
            mode = "0750";
          }
        ];

        services.unbound = {
          enable = true;
          # resolved stays the system resolver and reaches this only through the gate's drop-in.
          resolveLocalQueries = false;
          settings = {
            server = {
              interface = ["127.0.0.1@${toString cfg.port}"];
              access-control = ["127.0.0.0/8 allow"];
              # Always the lowest-RTT forwarder (endeavour from campus): gaia's answers pick farther CDN servers.
              fast-server-permil = 1000;
              fast-server-num = 1;
              # A campus-only answer need not be covered by the zone's public signatures.
              domain-insecure = cfg.campusDomains;
              edns-buffer-size = 1232;
            };
            forward-zone =
              [
                {
                  name = ".";
                  forward-addr = fleet;
                  # Mesh down: recurse from the campus address instead of failing.
                  forward-first = "yes";
                }
              ]
              ++ map (zone: {
                name = "${zone}.";
                forward-addr = cfg.campusResolvers;
              })
              cfg.campusDomains;
          };
        };
      };
    };
  };
}
