# desktop.networkmanager — NetworkManager with OpenVPN, DNS handed to resolved when it runs.
{...}: {
  den.aspects.desktop.networkmanager.nixos = {
    config,
    lib,
    modulesPath,
    pkgs,
    ...
  }: let
    cfg = config.cosmos.networking;
    wpaModule = builtins.readFile (modulesPath + "/services/networking/wpa_supplicant.nix");
  in {
    # nixpkgs runs wpa_supplicant unprivileged, and NM's bus policy then drops its non-Properties
    # signals (DeviceFound, BSSAdded, …), so NM never sees Wi-Fi P2P peers such as Miracast TVs.
    services.dbus.packages =
      lib.warnIf (lib.hasInfix "org.freedesktop.NetworkManager" wpaModule) ''
        modules/den/aspects/desktop/networkmanager.nix: nixpkgs' wpa_supplicant module now mentions NM's bus name.
        If it lets the wpa_supplicant user signal NetworkManager, delete the wpa-supplicant-signals policy here.
      '' [
        (pkgs.writeTextDir "share/dbus-1/system.d/wpa-supplicant-signals.conf" ''
          <!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
           "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
          <busconfig>
            <policy user="wpa_supplicant">
              <allow send_destination="org.freedesktop.NetworkManager" send_type="signal"/>
            </policy>
          </busconfig>
        '')
      ];

    # nixpkgs' udev rule restarts wpa_supplicant whenever a wlan netdev comes or goes, which kills
    # every Wi-Fi P2P group the moment its p2p-<wlan>-N interface appears; skip it for those.
    services.udev.extraRules =
      lib.warnIfNot (lib.hasInfix ''RUN+="${"$"}{systemctl} try-restart wpa_supplicant.service"'' wpaModule) ''
        modules/den/aspects/desktop/networkmanager.nix: nixpkgs' wpa_supplicant udev restart rule changed.
        If it now skips p2p-* interfaces, delete the p2p_skip_wpa_restart GOTO/LABEL pair here.
      '' (lib.mkMerge [
        (lib.mkBefore ''
          SUBSYSTEM=="net", KERNEL=="p2p-*", GOTO="p2p_skip_wpa_restart"
        '')
        (lib.mkAfter ''
          LABEL="p2p_skip_wpa_restart"
        '')
      ]);

    cosmos.system.impermanence.persist.directories = ["/etc/NetworkManager"];
    networking.networkmanager = {
      enable = true;
      plugins = [pkgs.networkmanager-openvpn];
      dns =
        if config.services.resolved.enable
        then "systemd-resolved"
        else if cfg.nameservers == []
        then "default"
        else "none";
    };
  };
}
