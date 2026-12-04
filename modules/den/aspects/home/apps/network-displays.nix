# home.network-displays — GNOME Network Displays: screen mirroring to Miracast and Chromecast sinks.
{...}: {
  den.aspects.home.network-displays = {
    homeManager = {pkgs, ...}: {
      home.packages = [pkgs.gnome-network-displays];
    };

    # The sink connects back for RTSP (7236) and DHCP on the ad-hoc p2p-<wlan>-N link; only
    # the paired display is on it, so trust the whole interface.
    provides.to-hosts.nixos = {...}: {
      networking.firewall = {
        trustedInterfaces = ["p2p-+"];
        # 5353: mDNS replies, or no Chromecast sink is listed.
        allowedUDPPorts = [5353];
        # Chromecast sinks pull the stream from an HTTP server on a random ephemeral port; only the
        # living-room KPN box (DIW7022-AE660D, hand-synced MAC) may connect, matched on MAC.
        extraCommands = ''
          ip46tables -A nixos-fw -p tcp --dport 32768:60999 -m mac --mac-source 44:15:24:ae:66:0d -j nixos-fw-accept
        '';
      };
    };
  };
}
