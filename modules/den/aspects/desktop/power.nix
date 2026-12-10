# desktop.power — upower, power-profiles-daemon, lid close without suspend, a power key that only powers off on a long hold and user write access to the battery charge limit.
{...}: {
  den.aspects.desktop.power.nixos = {
    config,
    lib,
    modulesPath,
    pkgs,
    ...
  }: let
    # Store paths: udev has no PATH, and NixOS validates absolute udev paths at
    # build time, before /run/current-system exists.
    chgrp = lib.getExe' pkgs.coreutils "chgrp";
    chmod = lib.getExe' pkgs.coreutils "chmod";
  in {
    services.upower.enable = true;
    services.power-profiles-daemon.enable = true;

    # Closing the lid only turns the panel off (the compositor's lid handling); suspend is manual.
    # A brushed power key locks and suspends (noctalia locks on PrepareForSleep); powering off needs logind's fixed 5 s hold.
    services.logind.settings.Login = {
      HandleLidSwitch = "ignore";
      HandleLidSwitchExternalPower = "ignore";
      HandlePowerKey = "suspend";
      HandlePowerKeyLongPress = "poweroff";
    };
    # nixpkgs leaves logind's trigger commented out, so a switch never applied logind.conf.
    # Its reloadIfChanged makes this a reload, not a session-killing restart.
    systemd.services.systemd-logind.restartTriggers =
      lib.warnIf (!lib.hasInfix "#systemd.services.systemd-logind.restartTriggers" (builtins.readFile (modulesPath + "/system/boot/systemd/logind.nix")))
      "desktop/power.nix: nixpkgs' logind module changed its restart trigger; delete the systemd-logind restartTriggers if it now reloads on logind.conf changes"
      [config.environment.etc."systemd/logind.conf".source];

    # noctalia's battery-threshold plugin writes the limit as the user. udev re-applies the
    # permissions on every battery hotplug/resume; a one-off chmod does not stick.
    users.groups.battery_ctl = {};
    cosmos.user.extraGroups = ["battery_ctl"];
    services.udev.extraRules = ''
      SUBSYSTEM=="power_supply", KERNEL=="BAT*", \
        RUN+="${chgrp} battery_ctl /sys$devpath/charge_control_end_threshold", \
        RUN+="${chmod} g+w /sys$devpath/charge_control_end_threshold"
    '';
  };
}
