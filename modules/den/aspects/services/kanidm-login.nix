# services.kanidm-login — kanidm accounts in <host>-login log in here: SSH (kanidm keys or POSIX password), console, PAM.
{...}: {
  den.aspects.services.kanidm-login = {
    # deadnix: skip
    kanidm-provision = {host, ...}: {
      posixGroups."${host.name}-login" = null;
      groups."${host.name}-login" = {
        overwriteMembers = false;
        members = ["lvdar"];
      };
    };

    nixos = {config, ...}: let
      loginGroup = "${config.networking.hostName}-login";
    in {
      services.kanidm = {
        client.settings.uri = "https://auth.lvdar.nl";
        unix = {
          enable = true;
          sshIntegration = true;
          settings = {
            # Log in as `lvdar`, not `lvdar@lvdar.nl`; /home/<name> links to the stable /home/<uuid>.
            uid_attr_map = "name";
            gid_attr_map = "name";
            home_alias = "name";
            kanidm.pam_allowed_login_groups = [loginGroup];
          };
        };
      };

      # Password SSH only for kanidm accounts; core.ssh keeps it off for everyone else.
      services.openssh.extraConfig = ''
        Match Group ${loginGroup}
          KbdInteractiveAuthentication yes
      '';

      # pam_kanidm in sshd-session talks to unixd's socket, which apparmor.d's profile lacks.
      # AuthorizedKeysCommand runs the kanidm_ssh_authorizedkeys wrapper, which execs the store binary.
      security.apparmor.includes."local/sshd-session" = ''
        @{att}/@{run}/kanidm-unixd/sock rw,
        /run/wrappers/wrappers.*/kanidm_ssh_authorizedkeys mrix,
        /nix/store/*/bin/kanidm_ssh_authorizedkeys rix,
        /run/kanidm-unixd/sock r,
        owner @{PROC}/@{pid}/maps r,
      '';
    };
  };
}
