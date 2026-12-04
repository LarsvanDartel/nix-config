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
