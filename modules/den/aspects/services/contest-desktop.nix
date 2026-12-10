# services.contest-desktop — kanidm contest-users get genix's team environment on the remote desktop, offline but for judge, auth and docs.
{
  den,
  inputs,
  lib,
  ...
}: let
  group = "contest-users";
  # Set by hand in kanidm (`group posix set --gidnumber`); the firewall and the daemon ACL match it.
  gid = toString 65600;
  genixBase = import ./_genix.nix {inherit inputs lib;};
  # team's other dotfiles hard-code /home/team.
  seeded = [".config/Code" ".vscode" ".config/mozilla" ".mozilla" ".config/nvim" ".config/autostart"];
in {
  den.aspects.services.contest-desktop = {
    includes = [den.aspects.services.remote-desktop];

    kanidm-provision.groups = {
      ${group}.overwriteMembers = false;
      # Nested: the judge and devdocs, not wiki (kiwix-wiki-users).
      domjudge-users.members = [group];
      kiwix-users.members = [group];
    };

    nixos = {pkgs, ...}: let
      team = (genixBase.extend []).home-manager.users.team;
      seed = pkgs.writeShellScript "contest-home" ''
        for p in ${lib.escapeShellArgs seeded}; do
          [ -e "${team.home-files}/$p" ] || continue
          mkdir -p "$(dirname "$HOME/$p")"
          cp -rsfT "${team.home-files}/$p" "$HOME/$p"
          find "$HOME/$p" -type d -exec chmod u+w {} +
        done
      '';
    in {
      services.kanidm.unix.settings.kanidm.pam_allowed_login_groups = [group];
      services.openssh.settings.DenyGroups = [group];

      # gnome-session re-execs through the login shell, so this reaches the desktop as well as terminals.
      environment.extraInit = ''
        case " $(${pkgs.coreutils}/bin/id -G) " in
          *" ${gid} "*)
            export PATH="${team.home.path}/bin:$PATH"
            export XDG_DATA_DIRS="${team.home.path}/share''${XDG_DATA_DIRS:+:$XDG_DATA_DIRS}"
            export JAVA_HOME="${team.home.sessionVariables.JAVA_HOME}"
            ;;
        esac
      '';

      systemd.user.services.contest-home = {
        description = "Seed a contest user's home with genix's team dotfiles";
        wantedBy = ["default.target"];
        before = ["graphical-session-pre.target"];
        unitConfig.ConditionGroup = gid;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = seed;
        };
      };

      # Fixed-output build logs would carry the internet through the daemon, outside the gid filter.
      systemd.tmpfiles.rules = ["a+ /nix/var/nix/daemon-socket - - - - group:${gid}:---"];

      # As coding-agents.nix's agent-egress. Loopback 32768-60999: IDEs and language servers talk over ephemeral ports.
      networking.firewall = {
        extraCommands = ''
          ip46tables -N contest-egress 2>/dev/null || true
          ip46tables -F contest-egress
          ip46tables -D OUTPUT -m owner --gid-owner ${gid} --suppl-groups -j contest-egress 2>/dev/null || true
          ip46tables -A OUTPUT -m owner --gid-owner ${gid} --suppl-groups -j contest-egress
          ip46tables -A contest-egress -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
          ip46tables -A contest-egress -m addrtype --dst-type LOCAL -p udp --dport 53 -j RETURN
          ip46tables -A contest-egress -m addrtype --dst-type LOCAL -p tcp --dport 53 -j RETURN
          iptables -w -A contest-egress -d 127.0.0.1 -p tcp --dport 32768:60999 -j RETURN
          ip6tables -w -A contest-egress -d ::1 -p tcp --dport 32768:60999 -j RETURN
          iptables -w -A contest-egress -d ${genixBase.edgeAddress} -p tcp --dport 443 -j RETURN
          ip46tables -A contest-egress -j REJECT
        '';
        extraStopCommands = ''
          ip46tables -D OUTPUT -m owner --gid-owner ${gid} --suppl-groups -j contest-egress 2>/dev/null || true
          ip46tables -F contest-egress 2>/dev/null || true
          ip46tables -X contest-egress 2>/dev/null || true
        '';
      };
    };
  };
}
