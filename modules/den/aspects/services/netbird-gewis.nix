# services.netbird-gewis — second NetBird client on GEWIS's control plane; log in once with `netbird-gewis up`.
{den, ...}: {
  den.aspects.services.netbird-gewis = {
    # fleet-dns keeps GEWIS's primary nameserver group to GEWIS's domains; see docs/src/notes/services-netbird-gewis.md#gewis-names-only.
    includes = [den.aspects.services.fleet-dns];

    # Host-scope homeManager is dropped by den; to-users is the edge into homes.
    provides.to-users.homeManager.cosmos.cli.shells.zsh.aliases.nbg = "netbird-gewis";

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      client = config.services.netbird.clients.gewis;
      url = {
        Scheme = "https";
        Host = "nb.gewis.nl:443";
        Path = "";
      };
      # Runs on every NetworkManager event; see docs/src/notes/services-netbird-gewis.md#tue-networks-only.
      gate = pkgs.writeShellScript "netbird-gewis-gate" ''
        # nb.gewis.nl; eduVPN is the interface eduvpn-client's NetworkManager profile creates.
        route="$(${pkgs.iproute2}/bin/ip -4 route get 131.155.74.68 2>/dev/null || true)"
        case "$route" in
          *" dev eduVPN "* | *" src 131.155."*) action=start ;;
          *) action=stop ;;
        esac
        exec ${config.systemd.package}/bin/systemctl "$action" --no-block ${client.service.name}.service
      '';
    in {
      assertions = [
        {
          assertion = config.networking.networkmanager.enable;
          message = "services.netbird-gewis starts its agent from a NetworkManager dispatcher script.";
        }
      ];

      systemd.services.${client.service.name}.wantedBy = lib.mkForce [];
      networking.networkmanager.dispatcherScripts = [{source = gate;}];

      # openresolv gives resolv.conf to whichever agent starts last; resolved
      # gives each agent split DNS on its own link.
      services.resolved.enable = true;

      services.netbird.clients.gewis = {
        port = 51821;
        # Root like wt0; hardened gates the CLI socket behind a group.
        hardened = false;

        config = {
          ManagementURL = url;
          AdminURL = url;
        };

        # Moves state NetBird hardcodes out of wt0's way; see docs/src/notes/services-netbird-gewis.md#two-agents-on-one-host.
        environment = {
          NB_NFTABLES_TABLE = "netbird-gewis";
          NB_USE_LEGACY_ROUTING = "true";
          NB_FWMARK_BASE = "0x1be00";
        };
      };

      cosmos.system.impermanence.persist.directories = [
        {
          directory = client.dir.state;
          user = "root";
          group = "root";
          mode = "0700";
        }
      ];
    };
  };
}
