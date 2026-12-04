# home.network-displays — GNOME Network Displays, Miracast screen mirroring over Wi-Fi Direct.
{...}: {
  den.aspects.home.network-displays = {
    homeManager = {pkgs, ...}: {
      home.packages = [pkgs.gnome-network-displays];
    };

    # The sink connects back for RTSP (7236) and DHCP on the ad-hoc p2p-<wlan>-N link; only
    # the paired display is on it, so trust the whole interface.
    provides.to-hosts.nixos = {...}: {
      networking.firewall.trustedInterfaces = ["p2p-+"];
    };
  };
}
