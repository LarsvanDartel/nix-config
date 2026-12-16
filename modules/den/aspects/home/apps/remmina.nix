# home.remmina — Remmina RDP client with the GEWISMGMT, endeavour and service-PC profiles.
{den, ...}: {
  den.aspects.home.remmina = {
    # Saved passwords go to the Secret Service, not the profile.
    includes = [den.aspects.home.keyring];

    provides.to-hosts.nixos = {
      config,
      lib,
      ...
    }: let
      userName = config.cosmos.user.name;
      servicePcs = ["pcgewisa" "pcgewisb" "pcgewisinfo"];
    in {
      # Keeps the SPN as typed (TERMSRV/gewismgmt): netbird-gewis's CNAME and search domain
      # would otherwise make krb5 ask AD for a principal it does not have.
      security.krb5 = {
        enable = true;
        settings.libdefaults = {
          dns_canonicalize_hostname = "fallback";
          # Literal quotes: a bare empty value is a krb5.conf syntax error.
          qualify_shortname = ''""'';
        };
      };
      # security.krb5 would otherwise add Kerberos to the login PAM stack.
      security.pam.krb5.enable = false;

      sops.secrets =
        {
          "keys/remmina/username".owner = userName;
        }
        // builtins.listToAttrs (map (pc: {
            name = "keys/remmina/${pc}/password";
            value.owner = userName;
          })
          servicePcs);

      sops.templates = builtins.listToAttrs (map (pc: {
          name = "remmina-${pc}.remmina";
          value = {
            owner = userName;
            content = lib.generators.toINI {} {
              remmina = {
                name = pc;
                group = "GEWIS";
                protocol = "RDP";
                server = pc;
                username = config.sops.placeholder."keys/remmina/username";
                # Remmina decrypts whatever else this key holds, so the real password can
                # only be reached through the Secret Service, which "." asks for.
                password = ".";
                scale = 2;
                quality = 9;
                network = "autodetect";
                keyboard_grab = 1;
              };
            };
          };
        })
        servicePcs);
    };

    homeManager = {
      config,
      lib,
      pkgs,
      osConfig,
      ...
    }: let
      servicePcs = ["pcgewisa" "pcgewisb" "pcgewisinfo"];
      remminaDir = "${config.xdg.dataHome}/remmina";
      # Remmina names saved profiles %G_%P_%N_%h, lowercased.
      profilePath = pc: "${remminaDir}/gewis_rdp_${pc}_${pc}.remmina";
    in {
      services.remmina = {
        enable = true;
        systemdService.enable = false;
      };

      cosmos.system.impermanence.persist.directories = [
        ".config/remmina"
        ".config/freerdp"
        ".local/share/remmina"
      ];

      # Remmina rewrites remmina.pref, so set the key in place. Client keymap: printable keys
      # follow the local Dvorak layout; Ctrl/Alt/Super combos stay physical (QWERTY).
      home.activation.remminaPrefs = lib.hm.dag.entryAfter ["writeBoundary"] ''
        run mkdir -p ${lib.escapeShellArg "${config.xdg.configHome}/remmina"}
        run ${lib.getExe pkgs.crudini} --set \
          ${lib.escapeShellArg "${config.xdg.configHome}/remmina/remmina.pref"} \
          remmina_pref rdp_use_client_keymap 1
      '';

      # Remmina replaces the symlink on connect and renames it to %G_%P_%N_%h; these names
      # match, and force/ln -sfn restore the link on the next activation.
      xdg.dataFile."remmina/gewis_rdp_gewismgmt_gewismgmt.remmina" = {
        force = true;
        text = lib.generators.toINI {} {
          remmina = {
            name = "GEWISMGMT";
            group = "GEWIS";
            protocol = "RDP";
            # Only reachable over netbird-gewis, whose DNS resolves it.
            server = "gewismgmt";
            username = "a10243";
            # The DNS realm, not the NetBIOS name: the server blocks NTLM, and
            # Kerberos finds the KDC through this realm's SRV records.
            domain = "GEWISWG.GEWIS.NL";
            # Dynamic resolution: the desktop follows the window size.
            scale = 2;
            # Remmina's default (0) turns off font smoothing, themes and more.
            quality = 9;
            network = "autodetect";
            # Win key, Alt+Tab and Super+… go to Windows; Right Ctrl toggles.
            keyboard_grab = 1;
            drive = "Downloads,${config.home.homeDirectory}/Downloads";
          };
        };
      };

      xdg.dataFile."remmina/fleet_rdp_endeavour_desktop.lvdar.nl.remmina" = {
        force = true;
        text = lib.generators.toINI {} {
          remmina = {
            name = "endeavour";
            group = "fleet";
            protocol = "RDP";
            # Mesh only (services.remote-desktop). GDM's greeter then asks for the kanidm login.
            server = "desktop.lvdar.nl";
            # endeavour's shared g-r-d credential (grdctl --system), not a kanidm account.
            username = "rdp";
            scale = 2;
            quality = 9;
            network = "autodetect";
            keyboard_grab = 1;
          };
        };
      };

      home.activation.remminaServicePcProfiles = lib.hm.dag.entryAfter ["writeBoundary"] (
        lib.concatMapStrings (pc: ''
          run ln -sfn ${osConfig.sops.templates."remmina-${pc}.remmina".path} ${lib.escapeShellArg (profilePath pc)}
        '')
        servicePcs
      );

      # The profile only carries a marker; this seeds the Secret Service with the password under
      # remmina's own schema (looked up by profile path). A missed seeding makes remmina ask once.
      systemd.user.services.remmina-secrets = let
        seeder = pkgs.writers.writePython3 "remmina-secrets" {
          libraries = [pkgs.python3Packages.secretstorage];
        } (builtins.readFile ./_remmina-secrets.py);
        pcs = builtins.toJSON (builtins.listToAttrs (map (pc: {
            name = pc;
            value = {
              secret = osConfig.sops.secrets."keys/remmina/${pc}/password".path;
              profile = profilePath pc;
            };
          })
          servicePcs));
      in {
        Unit = {
          Description = "Seed Remmina's service-PC passwords into the Secret Service";
          After = ["gnome-keyring.service"];
        };
        Service = {
          Type = "oneshot";
          Restart = "on-failure";
          RestartSec = "5s";
          ExecStart = "${seeder} ${lib.escapeShellArg pcs}";
        };
        Install.WantedBy = ["default.target"];
      };
    };
  };
}
