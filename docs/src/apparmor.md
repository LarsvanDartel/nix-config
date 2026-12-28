# AppArmor

`core.apparmor` (in `roles.default`) turns on AppArmor and loads [apparmor.d](https://github.com/roddhjav/apparmor.d) profiles plus a few hand-written ones. It runs on the servers. **voyager `excludes` it**: it reboots daily, so the load time lands on every boot, and its biggest risks (zen, the session) have no profile anyway. Every policy shares one mode, `cosmos.security.apparmor.state`, and every server runs **`enforce`**. A host can set `complain` to review a change first.

## Pieces

- **`pkgs.apparmor-d`** (`modules/pkgs/apparmor-d.nix`): apparmor.d built with its `prebuild` tool for NixOS.
  - `@{bin}`/`@{sbin}`/`@{lib}` gain a `/{nix/store/*/,}` prefix, so profiles attach to `/nix/store/*/bin/<x>`.
  - A sed gives exec rules priorities. Without it, the store glob turns FHS "exact path beats glob" rules into `conflicting x modifiers` errors.
  - A second sed adds `attach_disconnected` to every profile header that lacks it (about a third of them; plain, without `attach_disconnected.path`, which upstream pairs with per-profile `@{att}` rules). Without it, a file or socket the process got from systemd (an activation socket, a path inside a sandboxed unit's mounts) fails with EACCES even in complain mode, and it isn't logged as `DENIED`. pcscd hung voyager's login this way: pam_u2f waited on it forever. smartd's start timed out on endeavour the same way.
  - nixpkgs' `roddhjav-apparmor-rules` is the raw, unbuilt source and is not loadable.
  - The rev is pinned. On a bump, `--replace-fail` fails loudly if upstream moved the `@{bin}`/`@{lib}` lines.
- **Coverage** (`cosmos.security.apparmor.coverage`):
  - `installed` (endeavour, gaia) loads `core/_apparmor/common.nix` plus the host's `hosts/_apparmor/<host>.nix`.
  - `daemons` (pioneer, telstar) loads only `core/_apparmor/daemons.nix`: running daemons and the privilege boundary. Parsing ~250 profiles is too slow on a Pi 3.
- **Hand-written profiles** for services apparmor.d doesn't cover. Each one sits next to its service:
  - `nginx` in `services/nginx.nix`;
  - `netbird-proxy` in `services/netbird/default.nix`;
  - `stalwart` in `services/stalwart.nix`;
  - `ntfy-sh` in `services/ntfy.nix`;
  - `agent-session` and its child `agent-sandbox` in `services/coding-agents.nix` (see [Networking & SSH](networking.md#coding-agents-on-endeavour)).

  These units run with `NoNewPrivileges`, so the profiles have no exec transitions: under NNP, a `Px` to another profile is refused.
- **NixOS drop-ins** (`core/apparmor.nix`, widening only):
  - `abstractions/base-strict.d/nixos`: store reads, `.*-wrapped` execs, and `bin/coreutils`. coreutils is one binary here, so upstream's `@{bin}/mkdir rix`-style rules never match. It also allows `/systemd/notify` and `/systemd/journal/*`, which is how a plain `attach_disconnected` profile sees systemd's sockets.
  - `abstractions/{,attached/}nameservice-strict.d/nixos`: nscd's socket. Every NSS lookup on NixOS goes through it, and apparmor.d only knows nscd's cache files.
  - `abstractions/authentication.d/nixos`: PAM runs `unix_chkpwd` through its setuid wrapper in `/run/wrappers`, so login, sudo and sshd-session reach `unix-chkpwd` by an explicit `Px`.
  - `local/<profile>` files for NixOS paths: the sshd host keys under `/persist`, dhcpcd's hooks, logind's varlink socket and similar. Rules for one service's paths sit in that service's module (restic's ssh key, smartd's mailer); endeavour's NFS exports and ZFS keyfile sit in the host.
  - `local/systemd-tmpfiles` is generated: every path in `systemd.tmpfiles.rules` and `.settings` gets read/write on itself, and below it for recursive types (`C`, `D`, `R`, `Z`, `e`, `x`) or a rule with an age. A new tmpfiles rule needs no AppArmor change: a switch runs tmpfiles before it reloads policy, so `systemd-tmpfiles-resetup` reloads AppArmor itself first. Paths with `%` specifiers or glob characters are skipped, so a rule on one of those needs a hand-written line.
  - `core.userborn` on the impermanent hosts: `/etc/{passwd,group,shadow}` are symlinks into `/var/lib/nixos`, and AppArmor checks the target. Its `nameservice-strict.d`, `authentication.d` and `local/` drop-ins allow the targets. Without them, `unix-chkpwd` can't read shadow and PAM refuses every login, the console included.
- **Other policies:**
  - podman containers get podman's `containers-default`. It is always enforced, and podman applies it only because core puts `apparmor_parser` on each oci-container unit's `path`. podman generates the profile itself and includes `<tunables/global>` only if `/etc/apparmor.d/tunables/global` exists, so core forwards that file to apparmor-profiles' (apparmor.d ships only `tunables/*.d`). Without it, the profile fails to parse and every container fails to start.
    - Core's `ExecReload` runs `aa-remove-unknown` but keeps `containers-default-*`. Before that change, every switch that touched a policy unloaded it, and `podman exec` and healthchecks failed in running containers (`change_onexec … label not found`).
  - k3s's pods (endeavour) run unconfined. containerd, like moby, enables AppArmor only if `/sbin/apparmor_parser` exists, and NixOS has none (`crictl info` still reports `disableApparmor: false`).
  - docker (endeavour) stays unconfined for the same reason. endeavour also disables apparmor.d's `docker`, `dockerd` and `containerd` profiles. They only half-attach: the store's `bin/dockerd` wrapper execs `libexec/docker/dockerd`, which no rule covers.

## Traps

- **Complain mode still enforces explicit `deny` rules.** The hand-written profiles' denies (secrets, `/persist`, other services' state) are live from day one. The NixOS drop-in `abstractions/base-strict.d/nixos` only widens access.
- **The LSM only loads after a reboot.** Enabling AppArmor puts `apparmor` into `lsm=`. Until the host reboots, `apparmor.service` is skipped (`ConditionSecurity=apparmor`).
- **Boot and switch cost.** nixpkgs' `apparmor.service` runs one `apparmor_parser` per policy, serially. Core replaces its `ExecStart`/`ExecReload` with `apparmor-load`, which makes one parallel (`-j auto`) call per mode instead. This runs on every boot and every switch that changes a policy.
  - It stays uncached. Store mtimes are constant, so the parser's cache can't tell when a profile changed. The parser also refuses to cache `--Complain`, which is how the mode is applied.
  - A cache was tried and reverted (2026-11-17: 2.2 s on pioneer). It needed every complain policy rewritten at build time, which wasn't worth it on servers that rarely reboot.
- **ssh reaches its child profiles by name.** NixOS has no `libexec/openssh/`, so `sshd-session`, `sshd-auth` and `sftp-server` attach through `px` rules in `local/sshd` and `local/sshd-session`, not by path.
  - The rules glob `/nix/store/*/libexec/`, not this generation's openssh. A switch reloads policy before sshd restarts, and the old sshd's next exec would otherwise land in a `null-` profile. In enforce that refuses every login for those seconds, including deploy-rs's rollback check.
- **Unconfined containers get host profiles.** apparmor.d's attachments (`/{nix/store/*/,}{,usr/}bin/<x>`) also match FHS paths inside a container. podman's containers run under `containers-default`, which keeps them out; k3s's pods are unconfined, so a pod binary that matches a host profile runs under it. Linuxserver and paperless entrypoints ran `usermod` and `groupmod` on the pod's own `/etc` this way, so endeavour disables those two profiles. A new app gets the check in [Adding an app](kubernetes.md#adding-an-app).
- **Some denials never reach the log.** In enforce, a capability the profile lacks can fail without any audit record, and complain mode shows nothing for it either. pam_systemd's ambient `CAP_WAKE_ALARM` for console logins hit this (`Failed to set ambient capabilities`); `local/login` grants it. After enabling enforce, also grep the journal for errors, not only for `DENIED`.
- **Rare runs can't be reviewed.** gaia disables the `grub-*` profiles: grub-install runs only when GRUB changes, so a review window never shows it.
- **NoNewPrivileges units refuse `px` and `cx` too.** dhcpcd and logrotate run with NNP, so their `local/` files pull the hooks, openresolv and `systemctl` into the profile with `ix`. In complain mode the refused transition only shows as `info="no new privs"`.
- **Store-path attachment reaches nix builds.** A store binary run inside a build sandbox attaches its profile like anywhere else. Enforce would then fail builds that write `/build` or their own output.
  - `git`, `systemd-hwdb` and `update-mime-database` are excluded.
  - nginx's config check runs a copy of the binary, so the profile doesn't attach. logrotate's check is allowed `/build/logrotate.conf`.
  - endeavour disables `sfdisk`, `mkfs-fat` and `mtools`: builds of disk images run them on their own output, which the profiles refuse. `fsck.fat` only reads it, so `local/fsck.fat` allows reading `/build`.
  - Emulated aarch64 builds on endeavour run qemu inside kmod and udevadm's profiles; `services/remote-builder.nix` adds a `base-strict.d/binfmt` drop-in for it.
- **Profiles core never loads:**
  - `systemd`, `systemd-user` and `sd*` are full-system policy.
  - `dbus-*` is pointless: dbus-broker is built without AppArmor.
  - `orca` collides with an unrelated binary.
  - `apparmor_parser` would confine the parser itself.
  - A set of desktop profiles still fails to compile on store paths.
  - `git`, `systemd-hwdb` and `update-mime-database` mostly run inside nix builds (see above). git also backs knot's and spindle's repos, which its user-repo profile doesn't know.

  The list is `excluded` in `core/apparmor.nix`.

## Operating

- **Logs:** journald keeps the audit records; no auditd is needed. To list what complain mode would have blocked:

  ```bash
  journalctl -b --grep 'apparmor="ALLOWED"' | grep -o 'profile="[^"]*"' | sort | uniq -c | sort -rn
  ```

- **Status:** `sudo aa-status`, and `ps -eo label,comm` for per-process labels.
- **A profile breaks something:** look for `apparmor="DENIED"` lines naming it.
  - apparmor.d profile: add its name to `cosmos.security.apparmor.disabledProfiles` in the host's `nixos` body.
  - Hand-written profile: add the missing allow rule, or drop the `deny` line it hit.
- **New software:** profiles are matched by attachment path against what is installed or running. To regenerate the lists, follow the procedure in the header of `core/_apparmor/match.py` (it uses `collect.sh` per host).
- **Won't boot:** pick the previous generation in the boot menu. On GRUB/extlinux hosts, adding `apparmor=0` to the kernel cmdline also works.
