# gaia — x86_64 public VPS: the fleet's only ingress and its NetBird control plane.
{
  den,
  inputs,
  ...
}: let
  inherit (import ../aspects/core/_networks.nix {inherit inputs;}) gaiaAddress6 homePrefix6;
in {
  den.hosts.x86_64-linux.gaia = {
    users.nixos = {};
    meshAddress = "100.68.38.155";
    meshAddress6 = "fd76:eec9:be98:fa33:dbe0:8efd:bdea:2d0a";
    server = true;
    # Its public name, deliberately: gaia runs the mesh control plane, so it
    # must be reachable for deploys when the mesh is broken.
    deployAddress = "mail.lvdar.nl";
    sshHostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILT7WtA9mgRcwDlP5Cw6ndr4SjFT1Wfk8idaf8fEA3Q5";
  };

  den.aspects.gaia = {
    includes = with den.aspects; [
      core.boot
      core.impermanence
      services.netbird
      services.crowdsec
      services.ntfy
      services.stalwart
      services.bulwark
      services.holiday-calendar
      services.birthday-calendar
      services.unbound
      services.edge-tunnel.server
      services.dot.edge
      services.app-ingress.edge
      services.undertow-turn
      services.gatus
      services.blackbox
      services.alloy
      services.restic
    ];

    nixos = {
      config,
      lib,
      ...
    }: let
      endeavourMesh = den.hosts.x86_64-linux.endeavour.meshAddress;
      endeavourMesh6 = den.hosts.x86_64-linux.endeavour.meshAddress6;
      denHosts = lib.attrNames (lib.mergeAttrsList (lib.attrValues den.hosts));
    in {
      imports = [
        inputs.nixos-facter-modules.nixosModules.facter
        {
          facter.reportPath = ./_facter/gaia.facter.json;
          # Headless: skip graphics (~800MB). Set here, not read from config,
          # to avoid recursion under den.
          facter.detected.graphics.enable = false;
        }
        inputs.disko.nixosModules.disko
        ./_hw/gaia/disko.nix
      ];

      cosmos.security.apparmor = rec {
        profiles = import ./_apparmor/gaia.nix;
        # grub-install runs only on a GRUB bump, too rarely for complain logs to vouch for its profile.
        disabledProfiles = lib.filter (lib.hasPrefix "grub-") profiles;
      };

      cosmos.system = {
        boot = {
          legacy = true;
          grub-device = "/dev/sda";
        };
        impermanence.device = "/dev/disk/by-label/nixos";
      };

      # Hetzner announces no IPv6 by DHCP or RA: the /64 and its gateway are static. IPv4 stays on DHCP.
      networking = {
        interfaces.enp1s0.ipv6.addresses = [
          {
            address = gaiaAddress6;
            prefixLength = 64;
          }
        ];
        defaultGateway6 = {
          address = "fe80::1";
          interface = "enp1s0";
        };
      };

      # home.lvdar.nl (whitelistFqdns) covers only home's IPv4 address.
      cosmos.services.crowdsec.whitelistCidrs = [homePrefix6];

      # endeavour, whose pods (firefly, traccar, vaultwarden) relay through gaia.nb.lvdar.nl:2525;
      # hand-synced with their k8s aspects.
      cosmos.services.stalwart.relayClients = [endeavourMesh endeavourMesh6];

      # DNS gives its address on endeavour. NetBird must use the copy here: it starts while endeavour is down.
      # Both families, as blackbox probes each.
      networking.hosts = lib.genAttrs ["127.0.0.1" "::1"] (_: ["auth.lvdar.nl"]);

      # No LAN behind this host. endeavour keeps :53 global for its LAN.
      cosmos.services.unbound.firewallInterfaces = [
        config.services.netbird.clients.default.interface
      ];

      # Same oisd list as endeavour: a public fallback would leak queries
      # and drop ad-blocking when something is already wrong.
      cosmos.services.unbound = {
        oisd = {
          enable = true;
          nsfw = true;
        };
        mesh.enable = true;
      };

      # NetBird's client owns mesh :53; same split as endeavour.
      cosmos.services.netbird.client.dnsResolverAddress = "127.0.0.1:15353";

      # netbird-mgmt's store.db *is* the mesh: losing it means re-enrolling
      # every peer. Excluded: crowdsec state/ (re-derived) and lookup tables.
      cosmos.services.restic = {
        repository = "sftp:u649268@u649268.your-storagebox.de:/gaia";

        paths = [
          "/persist/var/lib/netbird-mgmt"
          "/persist/var/lib/netbird"
          "/persist/var/lib/netbird-proxy"
          "/persist/var/lib/crowdsec"
          "/persist/var/lib/acme"
          "/persist/var/lib/unbound"
          "/persist/var/lib/stalwart"
          # uid/gid map, so restored files keep their owners.
          "/persist/var/lib/nixos"
          # The sops age key and the SSH host keys.
          "/persist/etc"
        ];

        exclude = [
          "/persist/var/lib/crowdsec/state"
          "/persist/var/lib/netbird-proxy/geolocation"
          "**/*.mmdb"
          "**/geonames_*.db"
        ];

        # Live SQLite store and live RocksDB — see quiesceServices in
        # services/restic.nix. Inbound senders retry during the stop.
        quiesceServices = ["netbird-management.service" "stalwart.service"];
      };

      # Kernel NAT to knot2's own SSH listener (hand-synced with services/tangled.nix sshPort); a NetBird L4 service
      # never forwarded here. Masquerade is required, or replies go to the client's public address and never route back.
      networking.nat = let
        knotSsh = "2223";
      in {
        enable = true;
        enableIPv6 = true;
        externalInterface = "enp1s0";
        forwardPorts = [
          {
            sourcePort = 22;
            destination = "${endeavourMesh}:${knotSsh}";
            proto = "tcp";
          }
          {
            sourcePort = 22;
            destination = "[${endeavourMesh6}]:${knotSsh}";
            proto = "tcp";
          }
        ];
        extraCommands = ''
          iptables -t nat -A POSTROUTING -d ${endeavourMesh} -p tcp --dport ${knotSsh} -j MASQUERADE
          iptables -A FORWARD -d ${endeavourMesh} -p tcp --dport ${knotSsh} -j ACCEPT
          ip6tables -t nat -A POSTROUTING -d ${endeavourMesh6} -p tcp --dport ${knotSsh} -j MASQUERADE
          ip6tables -A FORWARD -d ${endeavourMesh6} -p tcp --dport ${knotSsh} -j ACCEPT
        '';
        extraStopCommands = ''
          iptables -t nat -D POSTROUTING -d ${endeavourMesh} -p tcp --dport ${knotSsh} -j MASQUERADE || true
          iptables -D FORWARD -d ${endeavourMesh} -p tcp --dport ${knotSsh} -j ACCEPT || true
          ip6tables -t nat -D POSTROUTING -d ${endeavourMesh6} -p tcp --dport ${knotSsh} -j MASQUERADE || true
          ip6tables -D FORWARD -d ${endeavourMesh6} -p tcp --dport ${knotSsh} -j ACCEPT || true
        '';
      };

      # DNAT skips INPUT, but the port must still be open.
      networking.firewall.allowedTCPPorts = [22];

      cosmos.system.journald.maxUse = "512M";

      # Via nginx, not netbird-proxy: management needs kanidm to start and
      # the proxy needs management.
      cosmos.services.netbird.oidc.idp = {
        domain = "auth.lvdar.nl";
        upstream = "[${endeavourMesh6}]:8443";
        # Public ones included: `auth.lvdar.nl` resolves to them here. Hand-synced with the isolation `gaia` class.
        ownAddresses = ["127.0.0.1" "::1" "46.225.18.220" gaiaAddress6 den.hosts.x86_64-linux.gaia.meshAddress den.hosts.x86_64-linux.gaia.meshAddress6];
      };

      # Dotted names probe as written, bare labels as subdomains. Explicit, not derived from netbird.services:
      # the order is the status page's, and not every target is a proxy service or worth probing.
      cosmos.services.gatus.endpoints = [
        "lvdar.nl"
        "jellyfin"
        "immich"
        "traccar"
        "seerr"
        "cloud"
        # `/` 302s to the login page, and grafana logs every non-200.
        "grafana/api/health"
        "ntfy"
        "auth"
        "kavita"
        "paperless"
        "bin"
        "vault"
        "hass"
      ];

      # Mesh names resolve through endeavour first, gaia as the fallback.
      cosmos.services.netbird.dnsPeers = ["endeavour" "gaia"];

      # Non-fleet peers get DNS only; panther (the phone) is an operator: it reaches the fleet, reached back only
      # through declared callbacks. A wrong policy cuts SSH to every host at once.
      cosmos.services.netbird.mesh = {
        fleet = denHosts;
        operators = ["panther"];
        # KDE Connect off the home LAN: the phone sends its UDP identity to voyager's mesh IP, then voyager
        # dials the phone's TCP port back. voyager is the only host with home.kde-connect.
        operatorCallbacks.kde-connect = {
          peers = ["voyager"];
          protocol = "tcp";
          ports = {
            start = 1714;
            end = 1764;
          };
        };
        resolvers = [
          "endeavour"
          "gaia"
        ];
      };

      system.stateVersion = "24.11";
    };
  };
}
