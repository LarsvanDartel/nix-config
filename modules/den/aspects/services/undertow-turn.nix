# services.undertow-turn — the TURN relay for Undertow's voice calls, a second coturn beside NetBird's own.
{
  inputs,
  lib,
  ...
}: let
  inherit (import ./_genix.nix {inherit inputs lib;}) edgeAddress;

  # Hand-synced with TURN_URLS in k8s/undertow.nix. NetBird's coturn has 3478-3479 and 5349-5350.
  port = 3480;
  # Below the ephemeral ports and NetBird's relay range (49152 and up).
  relayPorts = {
    from = 28000;
    to = 31999;
  };
in {
  den.aspects.services.undertow-turn.nixos = {
    config,
    lib,
    pkgs,
    ...
  }: let
    template = "undertow-turn.conf";

    # Anyone can get credentials, so the relay must not lead into the mesh, the LAN or this host.
    deniedPeers = [
      "0.0.0.0-0.255.255.255"
      "10.0.0.0-10.255.255.255"
      "100.64.0.0-100.127.255.255"
      "127.0.0.0-127.255.255.255"
      "169.254.0.0-169.254.255.255"
      "172.16.0.0-172.31.255.255"
      "192.0.0.0-192.0.0.255"
      "192.168.0.0-192.168.255.255"
      "198.18.0.0-198.19.255.255"
      "240.0.0.0-255.255.255.255"
    ];

    # Two relayed players meet on this host's own address. That traffic uses lo, which the firewall
    # trusts, so without this rule the relay would reach every UDP service here.
    range = "${toString relayPorts.from}:${toString relayPorts.to}";
    localRule = "OUTPUT -p udp --sport ${range} -m addrtype --dst-type LOCAL -m udp ! --dport ${range} -j REJECT";
  in {
    sops.secrets."undertow/turn-secret" = {
      sopsFile = config.cosmos.security.sops.commonFile;
      generate = {
        rule = "hex";
        length = 32;
      };
    };

    sops.templates.${template} = {
      restartUnits = ["undertow-turn.service"];
      content = ''
        listening-ip=${edgeAddress}
        relay-ip=${edgeAddress}
        listening-port=${toString port}
        min-port=${toString relayPorts.from}
        max-port=${toString relayPorts.to}
        realm=undertow.lvdar.nl
        use-auth-secret
        static-auth-secret=${config.sops.placeholder."undertow/turn-secret"}
        fingerprint
        no-tls
        no-tcp-relay
        no-multicast-peers
        ${lib.concatMapStringsSep "\n" (range: "denied-peer-ip=${range}") deniedPeers}
        # A player holds one allocation per URL, network interface and crewmate.
        user-quota=100
        total-quota=2000
        # Bytes per second; Opus needs about 10000.
        max-bps=25000
        userdb=/run/undertow-turn/turndb
        pidfile=/run/undertow-turn/turnserver.pid
        log-file=stdout
        no-software-attribute
      '';
    };

    systemd.services.undertow-turn = {
      description = "TURN relay for Undertow voice calls";
      after = ["network-online.target"];
      wants = ["network-online.target"];
      wantedBy = ["multi-user.target"];
      # The listening address may come up late; never give up on it.
      unitConfig.StartLimitIntervalSec = 0;

      serviceConfig = {
        ExecStart = "${lib.getExe' pkgs.coturn "turnserver"} -c %d/${template}";
        LoadCredential = "${template}:${config.sops.templates.${template}.path}";
        Restart = "always";
        RestartSec = "5s";
        RuntimeDirectory = "undertow-turn";
        RuntimeDirectoryMode = "0700";

        DynamicUser = true;
        CapabilityBoundingSet = [""];
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateUsers = true;
        ProcSubset = "pid";
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        RestrictAddressFamilies = ["AF_INET" "AF_INET6" "AF_UNIX"];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = ["@system-service" "~@privileged @resources"];
        UMask = "0077";
      };
    };

    networking.firewall = {
      allowedTCPPorts = [port];
      allowedUDPPorts = [port];
      allowedUDPPortRanges = [relayPorts];
      extraCommands = ''
        iptables -w -D ${localRule} 2>/dev/null || true
        iptables -w -A ${localRule}
      '';
      extraStopCommands = ''
        iptables -w -D ${localRule} 2>/dev/null || true
      '';
    };
  };
}
