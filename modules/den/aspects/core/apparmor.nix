# core.apparmor — AppArmor with apparmor.d profiles (one state for every policy, enforce unless a host opts out) and the NixOS adaptations they need.
{...}: {
  den.aspects.core.apparmor.nixos = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (lib.options) mkOption;
    inherit (lib.types) enum listOf str;

    cfg = config.cosmos.security.apparmor;

    # Every configured tmpfiles path (and its `.#` replacement temp), so a new rule needs no hand-written allow;
    # recursive only for recursive types or an age. Paths with specifiers or AppArmor metacharacters are skipped.
    tmpfilesRules = let
      fields = r: lib.filter (s: lib.isString s && s != "") (builtins.split "[[:space:]]+" r);
      unquote = p: lib.removePrefix "'" (lib.removeSuffix "'" (lib.removePrefix "\"" (lib.removeSuffix "\"" p)));
      isDeep = type: age: builtins.match "[CDRXZex].*" type != null || (age != null && age != "-");
      fromRules = map (r: let
        f = fields r;
      in {
        path = unquote (lib.elemAt f 1);
        deep = isDeep (lib.head f) (
          if lib.length f > 5
          then lib.elemAt f 5
          else null
        );
      }) (lib.filter (r: lib.length (fields r) > 1) config.systemd.tmpfiles.rules);
      fromSettings = lib.concatMap (lib.mapAttrsToList (path: types: {
        inherit path;
        deep = lib.any (t: isDeep t (types.${t}.age or null)) (lib.attrNames types);
      })) (lib.attrValues config.systemd.tmpfiles.settings);
      safe = lib.filter (e: builtins.match "/[A-Za-z0-9._+@:=/-]*" e.path != null) (fromRules ++ fromSettings);
    in
      lib.concatMapStrings (e: let
        p = lib.removeSuffix "/" e.path;
      in ''
        ${p}${
          if e.deep
          then "{,/**}"
          else "{,/}"
        } rwk,
        ${lib.removeSuffix "/" (dirOf p)}/.#${baseNameOf p}* rw,
      '') (lib.unique safe);

    # Reached by name from local/sshd*, never by path (NixOS has no libexec/openssh/), so match.py cannot list them.
    sshChain = ["sshd-session" "sshd-auth" "sftp-server"];
    baseline =
      if cfg.coverage == "installed"
      then import ./_apparmor/common.nix ++ sshChain
      else import ./_apparmor/daemons.nix;

    excluded = [
      # Full-system policy (PID 1, user managers, systemd-executor): out of scope.
      "sd"
      "sd-mount"
      "sd-umount"
      "sdu"
      "systemd"
      "systemd-user"
      # Attached by AppArmorProfile= unit drop-ins, and dbus-broker has no AppArmor mediation.
      "dbus-system"
      "dbus-session"
      # Name collisions: an unrelated bin/orca; the parser apparmor.service itself runs.
      "orca"
      "apparmor_parser"
      # Still "conflicting x modifiers" on store paths after the package's priority fix.
      "aa-notify"
      "bitwarden"
      "claude"
      "claude-desktop"
      "code"
      "discord"
      "dolphin"
      "element-desktop"
      "exo-open"
      "freetube"
      "gio-launch-desktop"
      "linuxqq"
      "mullvad-gui"
      "protonmail"
      "session-desktop"
      "signal-desktop"
      "spotify"
      "superproductivity"
      "vesktop"
      "wechat"
      "wechat-appimage"
      "wechat-universal"
      "xdg-email"
      "xdg-open"
      # Store-path attachment confines nix build sandboxes, where these write /build and their own outputs.
      # git also backs knot/spindle repos, which its user-repo profile doesn't know.
      "git"
      "systemd-hwdb"
      "update-mime-database"
    ];

    # One parallel apparmor_parser call per mode instead of nixpkgs' one per policy; uncached on purpose.
    # See docs/src/apparmor.md#traps.
    enabledPolicies = lib.filterAttrs (_: p: p.state != "disable") config.security.apparmor.policies;
    policyDir = config.environment.etc."apparmor.d".source;
    loadPolicies = pkgs.writeShellScript "apparmor-load" (lib.concatStrings (lib.mapAttrsToList (state: names: ''
      ${pkgs.apparmor-parser}/bin/apparmor_parser "$1" --verbose -j auto ${lib.optionalString (state == "complain") "--Complain"} \
        ${lib.concatMapStringsSep " " (n: "${policyDir}/${n}") names}
    '') (lib.groupBy (n: enabledPolicies.${n}.state) (lib.attrNames enabledPolicies))));

    # podman and k3s's containerd load their default profiles themselves; dropping one breaks exec in running containers.
    removeUnknown = pkgs.writeShellScript "apparmor-remove-unknown" ''
      ${pkgs.apparmor-utils}/bin/aa-remove-unknown -n \
        | ${pkgs.gnused}/bin/sed -n "s/^Would remove '\(.*\)'$/\1/p" \
        | { ${pkgs.gnugrep}/bin/grep -v '^containers-default-' || true; } \
        | while IFS= read -r profile; do
          printf '%s' "$profile" > /sys/kernel/security/apparmor/.remove
        done
    '';
  in {
    options.cosmos.security.apparmor = {
      state = mkOption {
        type = enum ["complain" "enforce"];
        default = "enforce";
        description = "Mode for every apparmor.d and hand-written policy.";
      };
      coverage = mkOption {
        type = enum ["installed" "daemons"];
        default = "installed";
        description = ''
          `installed`: every apparmor.d profile matching software on the host (core/_apparmor/common.nix plus the host's list).
          `daemons`: only running daemons and the privilege boundary, for hosts too slow to parse ~250 profiles each boot.
        '';
      };
      profiles = mkOption {
        type = listOf str;
        default = [];
        description = "Host-specific apparmor.d profile names, on top of the coverage baseline.";
      };
      disabledProfiles = mkOption {
        type = listOf str;
        default = [];
        description = "apparmor.d profile names to drop on this host.";
      };
    };

    imports = [
      {
        systemd.services.apparmor.serviceConfig = {
          ExecStart = lib.mkForce ["${loadPolicies} --add"];
          ExecReload = lib.mkForce ["${loadPolicies} --replace" "${removeUnknown}"];
        };
        # A switch runs tmpfiles before it reloads policy, so a new path would be denied by the old one.
        systemd.services.systemd-tmpfiles-resetup.serviceConfig.ExecStartPre = "${config.systemd.package}/bin/systemctl try-reload-or-restart apparmor.service";
      }
    ];

    config = {
      security.apparmor = {
        enable = true;
        # Before nixpkgs' apparmor-profiles: apparmor.d's tunables/*.d must win the include search.
        packages = lib.mkBefore [pkgs.apparmor-d];
        policies = lib.genAttrs (lib.subtractLists (excluded ++ cfg.disabledProfiles) (lib.unique (baseline ++ cfg.profiles))) (name: {
          inherit (cfg) state;
          path = "${pkgs.apparmor-d}/etc/apparmor.d/${name}";
        });
        includes = {
          # Only widens (complain still enforces denies). coreutils is one binary, so `@{bin}/<util>` rules miss it;
          # the package's plain attach_disconnected sees systemd's sockets as /systemd/... .
          "abstractions/base-strict.d/nixos" = ''
            /nix/store/** r,
            /nix/store/*/{bin,sbin,lib,lib64,libexec}/** mr,
            /nix/store/*/{bin,sbin,libexec}/{,**/}.*-wrapped{,_} mrix,
            /nix/store/*-coreutils{,-full}-[0-9]*/bin/coreutils mrix,
            /systemd/notify w,
            /systemd/journal/{socket,dev-log} w,
            /systemd/journal/stdout rw,
          '';
          # Every NSS lookup goes through nscd's socket; apparmor.d only knows nscd's cache files.
          "abstractions/nameservice-strict.d/nixos" = ''
            @{run}/nscd/socket rw,
          '';
          "abstractions/attached/nameservice-strict.d/nixos" = ''
            @{att}@{run}/nscd/socket rw,
            @{att}/nscd/socket rw,
            @{att}@{run}/systemd/userdb/io.systemd.Machine rw,
          '';
          # su, sudo and fusermount reattach paths but include the plain nameservice abstraction.
          "abstractions/app/sudo.d/nixos" = ''
            @{att}@{run}/nscd/socket rw,
          '';
          "abstractions/app/fusermount.d/nixos" = ''
            @{att}@{run}/nscd/socket rw,
          '';
          # PAM runs the setuid wrapper, which execs the store unix_chkpwd inside the same profile.
          "abstractions/authentication.d/nixos" = ''
            /run/wrappers/wrappers.*/unix_chkpwd Px -> unix-chkpwd,
          '';
          "local/unix-chkpwd" = ''
            /run/wrappers/wrappers.*/unix_chkpwd mr,
            @{bin}/unix_chkpwd rix,
          '';
          # Globs, not this generation's openssh: a switch reloads policy before sshd restarts on the new store path.
          "local/sshd" = ''
            /nix/store/*/libexec/sshd-session px -> sshd-session,
            ${lib.concatMapStrings (k: "${k.path} r,\n${k.path}.pub r,\n") config.services.openssh.hostKeys}
          '';
          "local/sshd-session" = ''
            /nix/store/*/libexec/sshd-auth px -> sshd-auth,
            /nix/store/*/libexec/sftp-server px -> sftp-server,
            @{att}@{run}/systemd/io.systemd.Login rw,
            signal send set=term peer=sshd-auth,
          '';
          "local/sshd-auth" = ''
            signal receive set=term peer=sshd-session,
          '';
          # pam_systemd gives local-seat sessions ambient CAP_WAKE_ALARM; enforce refuses it without an audit record.
          "local/login" = ''
            @{att}@{run}/systemd/io.systemd.Login rw,
            capability wake_alarm,
          '';
          "local/systemd-logind" = ''
            @{run}/systemd/io.systemd.Login rw,
          '';
          # NoNewPrivileges unit: px/cx are refused, so the hooks, openresolv and systemctl stay here (ix).
          "local/dhcpcd" = ''
            priority=2 /nix/store/*-dhcpcd-*/libexec/dhcpcd-run-hooks rix,
            priority=2 @{sbin}/resolvconf rix,
            @{bin}/systemctl rix,
            include <abstractions/app/systemctl>
            capability sys_ptrace,
            / r,
            /etc/resolvconf.conf r,
            @{run}/resolvconf/{,**} rwk,
            @{sys}/devices/**/net/*/uevent r,
            @{sys}/devices/virtual/net/*/bridge/bridge_id r,
            @{run}/netns/ r,
          '';
          # Called as root on files dhcpcd's user owns; upstream's rules are owner-only.
          "local/resolvconf" = ''
            capability sys_resource,
            @{run}/resolvconf/{,**} rwk,
          '';
          # NoNewPrivileges unit: the systemctl child profile is refused. The build-time config check reads /build.
          "local/logrotate" = ''
            priority=2 @{bin}/systemctl rix,
            include <abstractions/app/systemctl>
            capability sys_ptrace,
            /build/logrotate.conf rk,
          '';
          # The nix package's own tmpfiles.d ages out build directories.
          "local/systemd-tmpfiles" = ''
            /nix/var/nix/builds/{,**} rwk,
            ${tmpfilesRules}
          '';
          "local/systemd-coredump" = ''
            network inet dgram,
            network inet6 dgram,
            @{PROC}/@{pids}/task/ r,
            @{PROC}/@{pids}/task/@{tid}/stat r,
            owner @{PROC}/@{pid}/oom_score_adj w,
          '';
          # disko's swapfile path; btrfs creates the file with `btrfs filesystem mkswapfile`.
          "local/swapon" = ''
            owner /.swapvol/swapfile rw,
          '';
          "local/btrfs" = ''
            owner /.swapvol/{,swapfile} rw,
          '';
          # Root's interactive pgrep and which search other users' /proc entries and PATH directories.
          "local/pgrep" = ''
            capability dac_read_search,
          '';
          "local/which" = ''
            capability dac_read_search,
          '';
          # networking.tempAddresses' udev rule.
          "local/systemd-udevd" = ''
            @{PROC}/sys/net/ipv6/conf/*/use_tempaddr rw,
          '';
          "local/systemd-journald" = ''
            @{run}/udev/data/+hwmon:hwmon@{int} r,
          '';
          "local/systemd-stdio-bridge" = ''
            unix bind type=stream,
          '';
          "local/machinectl" = ''
            /dev/ptmx rw,
          '';
          "local/btop" = ''
            @{sys}/devices/**/net/*/statistics/{rx,tx}_bytes r,
            @{sys}/devices/**/block/**/stat r,
            @{sys}/fs/cgroup/cpuset.cpus.effective r,
          '';
          # podman's containers-default parses only if tunables/global exists, and apparmor.d ships none.
          # See docs/src/apparmor.md#pieces.
          "tunables/global" = ''
            include "${pkgs.apparmor-profiles}/etc/apparmor.d/tunables/global"
          '';
        };
      };

      environment.systemPackages = [pkgs.apparmor-parser];

      # podman applies containers-default only when it finds apparmor_parser on PATH.
      systemd.services = lib.mkIf (config.virtualisation.oci-containers.backend == "podman") (
        lib.mapAttrs' (_: c: lib.nameValuePair c.serviceName {path = [pkgs.apparmor-parser];})
        config.virtualisation.oci-containers.containers
      );
    };
  };
}
