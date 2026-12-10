# services.fleet-dns — resolves every name through a local unbound that forwards to the fleet's resolvers.
{den, ...}: let
  fleet = map (name: den.hosts.x86_64-linux.${name}.meshAddress) ["endeavour" "gaia"];
in {
  den.aspects.services.fleet-dns = {
    includes = [den.aspects.services.netbird.client];

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.types) port listOf str;

      cfg = config.cosmos.services.fleet-dns;
      unbound = config.services.unbound;
      resolvectl = "${config.systemd.package}/bin/resolvectl";
      bypass = "/run/systemd/resolved.conf.d/fleet-dns-bypass.conf";

      # A link claiming ~. ties with the global scope; see docs/src/notes/services-fleet-dns.md#links-claiming-everything.
      narrowLinks = pkgs.writeShellScript "fleet-dns-links" ''
        ${resolvectl} domain | while IFS= read -r line; do
          case "$line" in
            "Link "*) ;;
            *) continue ;;
          esac
          iface="''${line#*(}"
          iface="''${iface%%)*}"
          domains="''${line#*):}"
          case " $domains " in
            *" ~. "*) ;;
            *) continue ;;
          esac

          keep=""
          for d in $domains; do
            [ "$d" = "~." ] || keep="$keep $d"
          done
          # shellcheck disable=SC2086
          ${resolvectl} domain "$iface" ''${keep:-""}
        done
      '';

      # Captive portals; see docs/src/notes/services-fleet-dns.md#captive-portals.
      cli = pkgs.writeShellApplication {
        name = "fleet-dns";
        text = ''
          case "''${1-}" in
            bypass)
              mkdir -p ${builtins.dirOf bypass}
              printf '[Resolve]\nDNS=\nDomains=\n' >${bypass}
              ;;
            restore) rm -f ${bypass} ;;
            *)
              echo "usage: fleet-dns bypass|restore" >&2
              exit 2
              ;;
          esac
          exec ${config.systemd.package}/bin/systemctl reload systemd-resolved.service
        '';
      };
    in {
      options.cosmos.services.fleet-dns = {
        port = mkOption {
          type = port;
          default = 5335;
          description = "Loopback port of the local forwarder; resolved's stub keeps :53.";
        };

        campusDomains = mkOption {
          type = listOf str;
          default = ["tue.nl"];
          description = ''
            Zones always asked of TU/e's own resolvers, which serve them from
            anywhere and give campus sources answers only campus gets.
          '';
        };

        campusResolvers = mkOption {
          type = listOf str;
          default = ["131.155.3.3" "131.155.2.3"];
          description = "TU/e's resolvers, as its campus DHCP hands them out.";
        };
      };

      config = {
        environment.systemPackages = [cli];

        cosmos.networking.nameservers = ["127.0.0.1:${toString cfg.port}"];
        services.resolved = {
          enable = true;
          settings.Resolve.Domains = ["~."];
        };

        systemd.services.fleet-dns-links = {
          description = "Keep ~. on resolved's global scope alone";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = narrowLinks;
          };
        };
        # resolved rewrites a link's file here whenever that link's DNS settings change.
        systemd.paths.fleet-dns-links = {
          wantedBy = ["paths.target"];
          pathConfig.PathChanged = "/run/systemd/resolve/netif";
        };

        cosmos.system.impermanence.persist.directories = [
          {
            directory = unbound.stateDir;
            inherit (unbound) user group;
            mode = "0750";
          }
        ];

        # Restart in place: every name resolves through it, and stop-before-activation holds DNS down for the switch.
        systemd.services.unbound.stopIfChanged = false;

        services.unbound = {
          enable = true;
          # resolved stays the system resolver and reaches this through its global DNS.
          resolveLocalQueries = false;
          settings = {
            server = {
              interface = ["127.0.0.1@${toString cfg.port}"];
              access-control = ["127.0.0.0/8 allow"];
              # Always the lowest-RTT forwarder (endeavour): gaia's answers pick farther CDN servers.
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
                  # Mesh down: recurse from this network instead of failing.
                  forward-first = "yes";
                }
              ]
              ++ map (zone: {
                name = "${zone}.";
                forward-addr = cfg.campusResolvers;
                # Off campus they answer only as the zone's authority; recurse when that falls short.
                forward-first = "yes";
              })
              cfg.campusDomains;
          };
        };
      };
    };
  };
}
