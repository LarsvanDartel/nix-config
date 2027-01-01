# services.remote-desktop — GNOME remote login over RDP on the mesh: g-r-d system daemon, GDM greeter, kanidm via PAM.
{den, ...}: let
  port = 3389;
  # Mesh-only; one host per name, as the record points at the host that runs this.
  domain = "desktop.lvdar.nl";
  grdHome = "/var/lib/gnome-remote-desktop";
in {
  den.aspects.services.remote-desktop = {
    includes = [den.aspects.services.kanidm-login];

    # Setup-key guests (contestants' laptops) may reach RDP and nothing else; see mesh.guests.
    # deadnix: skip
    netbird-mesh-guest = {host, ...}: {
      rdp = {
        peers = [host.name];
        protocol = "tcp";
        ports = {
          start = port;
          end = port;
        };
      };
    };

    mesh-dns-record = {host, ...}: {${domain} = [host.meshAddress6 host.meshAddress];};

    nixos = {
      config,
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
      # keyd on voyager turns a lone Super tap into F19 (desktop/keyd.nix), so F19 opens the overview too.
      services.desktopManager.gnome.extraGSettingsOverrides = ''
        [org.gnome.shell.keybindings]
        toggle-overview=['<Super>s','F19']
      '';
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
        # Self-signed pair for grdctl --system rdp set-tls-*; regenerated once when it lacks the domain.
        preStart = ''
          if [ ! -s ${grdHome}/tls.key ] || [ ! -s ${grdHome}/tls.crt ] \
            || ! ${lib.getExe pkgs.openssl} x509 -noout -ext subjectAltName -in ${grdHome}/tls.crt | grep -qF DNS:${domain}; then
            ${lib.getExe pkgs.openssl} req -x509 -newkey rsa:4096 -sha256 -nodes -days 3650 \
              -subj /CN=${domain} -addext subjectAltName=DNS:${domain},DNS:${config.networking.hostName}.${config.cosmos.services.netbird.dnsDomain} \
              -keyout ${grdHome}/tls.key -out ${grdHome}/tls.crt
            chmod 0600 ${grdHome}/tls.key
          fi
        '';
      };

      # GDM 51.2 gates CreateRemoteDisplay on manage-user-displays; g-r-d 51.0's rules file lacks it.
      # User only: polkit 128 leaves subject.system_unit unset here, so upstream's unit check never matches.
      security.polkit.extraConfig =
        lib.warnIf (pkgs.gnome-remote-desktop.version != "51.0") ''
          modules/den/aspects/services/remote-desktop.nix: nixpkgs' gnome-remote-desktop moved off 51.0. If its
          share/polkit-1/rules.d/20-gnome-remote-desktop.rules grants manage-user-displays
          (GNOME/gnome-remote-desktop@01d6d76), delete this polkit rule; else bump this guard.
        '' ''
          polkit.addRule(function(action, subject) {
            if (action.id === "org.gnome.displaymanager.displayfactory.manage-user-displays" &&
                subject.user === "gnome-remote-desktop")
              return polkit.Result.YES;
          });
        '';

      systemd.user.services.gnome-remote-desktop-handover.wantedBy = ["gnome-session.target"];
    };
  };
}
