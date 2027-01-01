# services.fleet-dns — resolves every name through a local unbound that forwards to the fleet's resolvers.
{
  den,
  inputs,
  ...
}: let
  inherit (import ../core/_networks.nix {inherit inputs;}) meshPrefix6;
  forwarders = ["endeavour" "gaia"];
  meshAddress = name: den.hosts.x86_64-linux.${name}.meshAddress6;
in {
  den.aspects.services.fleet-dns = {
    includes = [den.aspects.services.netbird.client den.policies.mesh-dns-record];

    # Host-scope homeManager is dropped by den; to-users is the edge into homes.
    provides.to-users.homeManager = {
      programs.noctalia.settings = {
        plugins = {
          source = [
            {
              name = "cosmos";
              kind = "path";
              location = "${./_fleet-dns}";
              enabled = true;
            }
          ];
          enabled = ["cosmos/fleet-dns"];
        };
        widget.dns.type = "cosmos/fleet-dns:status";
        # Default order: between home.noctalia's two halves of the bar's end, after netbird.
        bar.default.end = ["dns"];
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      mesh-dns-record,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.types) port listOf str;

      cfg = config.cosmos.services.fleet-dns;
      unbound = config.services.unbound;
      systemd = config.systemd.package;
      ip = "${pkgs.iproute2}/bin/ip";
      meshRoute = "unreachable ${cfg.meshPrefix} metric 4294967295";
      resolvectl = "${systemd}/bin/resolvectl";
      dropin = "/run/systemd/resolved.conf.d/fleet-dns-bypass.conf";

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
      bypass = pkgs.writeShellScript "fleet-dns-bypass" ''
        if [ "$1" = on ]; then
          mkdir -p ${builtins.dirOf dropin}
          printf '[Resolve]\nDNS=\nDomains=\n' >${dropin}
        else
          rm -f ${dropin}
        fi
        exec ${systemd}/bin/systemctl reload systemd-resolved.service
      '';

      cli = pkgs.writeShellApplication {
        name = "fleet-dns";
        runtimeInputs = [pkgs.dnsutils pkgs.jq systemd];
        text = ''
          # Milliseconds a server takes to answer `. NS`, or null when it does not.
          probe() {
            local out ms
            out="$(dig +time="$3" +tries=1 -p "$2" @"$1" . NS 2>/dev/null)" || {
              echo null
              return
            }
            case "$out" in
              *"status: NOERROR"*) ms="$(sed -n 's/^;; Query time: \([0-9]*\) msec$/\1/p' <<<"$out")" ;;
              *) ms="" ;;
            esac
            echo "''${ms:-null}"
          }

          case "''${1-}" in
            status)
              bypass=false
              systemctl is-active --quiet fleet-dns-bypass.service && bypass=true
              unbound=false
              [ "$(probe 127.0.0.1 ${toString cfg.port} 2)" != null ] && unbound=true
              {
                ${lib.concatMapStrings (name: ''
              jq -n --arg name ${name} --argjson ms "$(probe ${meshAddress name} 53 1)" '{$name, $ms}'
            '')
            forwarders}
              } | jq -cs --argjson bypass "$bypass" --argjson unbound "$unbound" '{$bypass, $unbound, forwarders: .}'
              ;;
            bypass) exec systemctl start fleet-dns-bypass.service ;;
            restore) exec systemctl stop fleet-dns-bypass.service ;;
            *)
              echo "usage: fleet-dns status|bypass|restore" >&2
              exit 2
              ;;
          esac
        '';
      };
    in {
      options.cosmos.services.fleet-dns = {
        port = mkOption {
          type = port;
          default = 5335;
          description = "Loopback port of the local forwarder; resolved's stub keeps :53.";
        };

        meshPrefix = mkOption {
          type = str;
          default = meshPrefix6;
          description = ''
            The prefix NetBird puts on wt0. While wt0 is down it is unreachable
            here, so forwarded queries fail at once instead of timing out on the uplink.
            Must equal wt0's prefix: a longer one would shadow the mesh.
          '';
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

        # Lowest priority, so wt0's own route wins whenever it exists; see docs/src/notes/services-fleet-dns.md#mesh-down-at-boot.
        systemd.services.fleet-dns-mesh-route = {
          description = "Fail sends to the mesh at once while wt0 is down";
          wantedBy = ["unbound.service"];
          before = ["unbound.service"];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${ip} -6 route replace ${meshRoute}";
            ExecStop = "${ip} -6 route del ${meshRoute}";
          };
        };

        # Wanted by nothing: a boot always starts on the fleet's resolvers.
        systemd.services.fleet-dns-bypass = {
          description = "Hand DNS back to the network's resolvers";
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${bypass} on";
            ExecStop = "${bypass} off";
          };
        };
        # The bar widget toggles the bypass without a password prompt.
        security.polkit.extraConfig = ''
          polkit.addRule(function(action, subject) {
            if (action.id === "org.freedesktop.systemd1.manage-units" &&
                action.lookup("unit") === "fleet-dns-bypass.service" &&
                (action.lookup("verb") === "start" || action.lookup("verb") === "stop") &&
                subject.isInGroup("wheel")) {
              return polkit.Result.YES;
            }
          });
        '';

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
              # Campus-only and mesh-only answers are not covered by their zones' public signatures.
              domain-insecure = cfg.campusDomains ++ [config.cosmos.services.netbird.dnsDomain] ++ lib.concatMap lib.attrNames mesh-dns-record;
              prefer-ip6 = true;
              edns-buffer-size = 1232;
            };
            forward-zone = [
              {
                name = ".";
                forward-addr = map meshAddress forwarders;
                # Mesh down: recurse from this network instead of failing.
                forward-first = "yes";
              }
            ];
            # Not forward-zone: off campus they refer delegated names (www.tue.nl) to other servers, which a
            # forwarder's client takes for an empty answer.
            stub-zone =
              map (zone: {
                name = "${zone}.";
                stub-addr = cfg.campusResolvers;
                stub-first = "yes";
              })
              cfg.campusDomains;
          };
        };
      };
    };
  };
}
