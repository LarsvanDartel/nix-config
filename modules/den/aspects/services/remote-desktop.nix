# services.remote-desktop — GNOME remote login over RDP on the mesh: g-r-d system daemon, GDM greeter, kanidm via PAM.
{den, ...}: let
  port = 3389;
  grdHome = "/var/lib/gnome-remote-desktop";
in {
  den.aspects.services.remote-desktop = {
    includes = [den.aspects.services.kanidm-login];

    nixos = {
      lib,
      pkgs,
      ...
    }: {
      cosmos.services.netbird.client.exposedPorts = [port];

      # grd.conf (grdctl --system), the shared RDP credential and the TLS pair; lost with the root wipe otherwise.
      cosmos.system.impermanence.persist.directories = [
        {
          directory = "/etc/gnome-remote-desktop";
          user = "gnome-remote-desktop";
          group = "gnome-remote-desktop";
          mode = "0755";
        }
        {
          directory = grdHome;
          user = "gnome-remote-desktop";
          group = "gnome-remote-desktop";
          mode = "0700";
        }
      ];

      services.desktopManager.gnome.enable = true;
      services.displayManager.gdm = {
        enable = true;
        # The greeter would suspend the whole server when idle.
        autoSuspend = false;
      };

      # GNOME's desktop defaults; on this server they would take over networking or publish on the LAN.
      networking.networkmanager.enable = false;
      hardware.bluetooth.enable = false;
      services.power-profiles-daemon.enable = false;
      services.avahi.enable = false;
      services.geoclue2.enable = false;
      services.dleyna.enable = false;
      services.gnome = {
        rygel.enable = false;
        gnome-user-share.enable = false;
        # Homes are ephemeral, so it would run on every first login after a boot.
        gnome-initial-setup.enable = false;
        gnome-browser-connector.enable = false;
        localsearch.enable = false;
        gnome-online-accounts.enable = false;
      };

      # roles.server defaults it off; the session needs it.
      fonts.fontconfig.enable = true;

      # NixOS ignores the units' [Install] sections.
      systemd.services.gnome-remote-desktop = {
        wantedBy = ["graphical.target"];
        # Self-signed pair for grdctl --system rdp set-tls-*; Remmina pins it on first use.
        preStart = ''
          if [ ! -s ${grdHome}/tls.key ] || [ ! -s ${grdHome}/tls.crt ]; then
            ${lib.getExe pkgs.openssl} req -x509 -newkey rsa:4096 -sha256 -nodes -days 3650 \
              -subj /CN=endeavour.nb.lvdar.nl -keyout ${grdHome}/tls.key -out ${grdHome}/tls.crt
            chmod 0600 ${grdHome}/tls.key
          fi
        '';
      };
      systemd.user.services.gnome-remote-desktop-handover.wantedBy = ["gnome-session.target"];
    };
  };
}
