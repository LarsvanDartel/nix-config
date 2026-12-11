# services.netbird.client — the NetBird agent every host runs to join the mesh.
{...}: {
  den.aspects.services.netbird.client.nixos = {
    config,
    lib,
    ...
  }: let
    inherit (lib.options) mkOption;
    inherit (lib.types) enum lines listOf nullOr port str;

    cfg = config.cosmos.services.netbird;
    agent = config.services.netbird.clients.default;

    # url.URL has no JSON marshalling: config.json stores the expanded Go struct.
    urlValue = host: {
      Scheme = "https";
      Host = "${host}:443";
      Path = "";
    };
  in {
    options.cosmos.services.netbird = {
      domain = mkOption {
        type = str;
        default = "netbird.lvdar.nl";
        description = "Domain of the control plane (dashboard, management, signal).";
      };

      dnsDomain = mkOption {
        type = str;
        default = "nb.lvdar.nl";
        description = "Suffix peers resolve each other under, e.g. endeavour.nb.lvdar.nl.";
      };

      client = {
        routingFeatures = mkOption {
          type = enum ["none" "client" "server" "both"];
          default = "none";
          description = ''
            "server" publishes a LAN subnet into the mesh. It turns on IP
            forwarding, so it stays off unless asked for.
          '';
        };

        dnsResolverAddress = mkOption {
          type = str;
          default = "";
          example = "127.0.0.1:15353";
          description = ''
            Fixed address for the agent's DNS resolver, for hosts whose :53
            belongs to another resolver that forwards the mesh domain here
            (cosmos.services.unbound.mesh). Empty lets the agent pick one.
          '';
        };

        exposedPorts = mkOption {
          type = listOf port;
          default = [];
          description = ''
            TCP ports opened on the NetBird interface only, so an app on
            0.0.0.0 is reachable from the mesh but not the LAN.
          '';
        };

        exposedUdpPorts = mkOption {
          type = listOf port;
          default = [];
          description = "The same as exposedPorts, for UDP.";
        };

        proxy = {
          reporter = mkOption {
            type = nullOr str;
            default = null;
            description = ''
              Mesh address of the host reporting netbird-proxy's address, set by
              services.netbird.proxy-target; null where the proxy does not target.
              See docs/src/notes/services-netbird.md#proxy-address.
            '';
          };

          stateDir = mkOption {
            type = str;
            default = "/var/lib/netbird-proxy-trust";
            readOnly = true;
            description = "Where the followed address and the files rendered from it live.";
          };

          addressFile = mkOption {
            type = str;
            default = "${cfg.client.proxy.stateDir}/address";
            readOnly = true;
            description = "netbird-proxy's mesh address. Empty until first learned, never cleared after.";
          };

          restartUnits = mkOption {
            type = listOf str;
            default = [];
            description = "Units that read the address only at start, restarted when it changes.";
          };
        };

        proxyRealIp = mkOption {
          type = lines;
          readOnly = true;
          # Glob: a missing file matches nothing instead of failing nginx, which then trusts nobody.
          default = lib.optionalString (cfg.client.proxy.reporter != null) ''
            include ${cfg.client.proxy.stateDir}/nginx-realip.conf*;
          '';
          description = ''
            nginx server-block directives restoring the visitor's address on a
            vhost netbird-proxy targets. Recurses X-Forwarded-For: the proxy
            appends to it but passes a client-sent X-Real-IP through untouched.
            Not for a vhost gated on proxyAllow, whose rules would then see the visitor.
          '';
        };

        proxyAllow = mkOption {
          type = lines;
          readOnly = true;
          default = lib.optionalString (cfg.client.proxy.reporter != null) ''
            include ${cfg.client.proxy.stateDir}/nginx-allow.conf*;
          '';
          description = ''
            nginx `allow` for netbird-proxy alone. Follow it with `deny all;`:
            the include matches nothing until the address is first learned.
          '';
        };
      };
    };

    config = {
      sops.secrets."keys/netbird/setup-key" = {};

      # The agent runs resolvconf with /var/lib/netbird as its working directory.
      security.apparmor.includes."local/resolvconf" = ''
        /var/lib/netbird/ r,
      '';

      networking.firewall.interfaces.${agent.interface} = {
        allowedTCPPorts = cfg.client.exposedPorts;
        allowedUDPPorts = cfg.client.exposedUdpPorts;
      };

      # One block: a dynamic attribute path cannot be split across definitions.
      systemd.services.${agent.suffixedName} = {
        # The resolver address lives in config.json, not the unit; without this
        # the old agent keeps holding :53, which unbound wants.
        restartTriggers = [cfg.client.dnsResolverAddress];

        environment =
          lib.warnIf (lib.versionAtLeast config.services.netbird.package.version "0.85.0") ''
            modules/den/aspects/services/netbird/client.nix: netbird ${config.services.netbird.package.version} has ML-KEM,
            the post-quantum WireGuard PSK. Add NB_ENABLE_PQ_MLKEM = "true" to this environment
            (permissive: strict cuts off panther until its app has ML-KEM), deploy every host, check
            `netbird status -d` shows "Quantum resistance: true" between fleet peers, then delete this guard.
          ''
          {};
      };

      cosmos.system.impermanence.persist.directories = [
        {
          directory = "/var/lib/netbird";
          user = "root";
          group = "root";
          mode = "0750";
        }
      ];

      services.netbird = {
        enable = true;
        useRoutingFeatures = cfg.client.routingFeatures;

        clients.default = {
          port = 51820;

          # Setup key: OIDC needs kanidm, which is published through the mesh. No systemdDependencies on
          # sops-install-secrets.service: that unit does not exist here and the agent stalls at NeedsLogin.
          login = {
            enable = true;
            setupKeyFile = config.sops.secrets."keys/netbird/setup-key".path;
          };

          # The agent rewrites config.json and defaults ServerSSHAllowed on; OpenSSH on :2222 is the only sshd.
          config = {
            ManagementURL = urlValue cfg.domain;
            AdminURL = urlValue cfg.domain;
            CustomDNSAddress = cfg.client.dnsResolverAddress;
            ServerSSHAllowed = false;
          };
        };
      };
    };
  };
}
