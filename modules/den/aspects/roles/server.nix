# roles.server — headless baseline. Included by server hosts.
{den, ...}: {
  # notify-failure is server-only: on laptops, suspend/resume churn makes it noise.
  den.aspects.roles.server.includes = [
    den.aspects.core.notify-failure
    den.aspects.core.reboot-required
    den.aspects.core.apparmor-review
    den.aspects.services.node-exporter
  ];

  den.aspects.roles.server.nixos = {
    config,
    lib,
    ...
  }: {
    services.getty.autologinUser = config.cosmos.user.name;

    security.sudo = {
      wheelNeedsPassword = false;
      execWheelOnly = true;
    };

    documentation = {
      enable = lib.mkDefault false;
      info.enable = lib.mkDefault false;
      man.enable = lib.mkDefault false;
      nixos.enable = lib.mkDefault false;
    };

    fonts.fontconfig.enable = lib.mkDefault false;

    time.timeZone = lib.mkDefault "UTC";

    users.mutableUsers = false;

    systemd = {
      services.NetworkManager-wait-online.enable = false;
      network.wait-online.enable = false;
      tmpfiles.rules = [
        "L+ /usr/local/bin - - - - /run/current-system/sw/bin/"
      ];
      enableEmergencyMode = false;
      settings.Manager = {
        # Not shorter: heavy builds on endeavour and SD-card IO stalls on pioneer outlast 20s.
        RuntimeWatchdogSec = "60s";
        RebootWatchdogSec = "30s";
      };
    };

    boot.kernel.sysctl = {
      "net.core.default_qdisc" = "fq";
      "net.ipv4.tcp_congestion_control" = "bbr";
    };
  };
}
