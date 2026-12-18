# core.coredump

systemd 262 added `systemd-coredumpd.service`, a socket daemon the kernel hands core dumps to, and `systemd-coredump-register.service`, which points `kernel.core_pattern` at that socket. nixpkgs' coredump module pulls both into `sysinit.target`.

The daemon needs the kernel's pidfd coredump info (`PIDFD_INFO_COREDUMP_SIGNAL`, Linux 7.1). On an older kernel its `ExecCondition` (`systemd-coredump --check-requirements`) fails, so systemd skips it. `systemd-coredump-register` is `BindsTo=` the daemon, so its job fails with `dependency`, and every unit's `OnFailure=` (core.notify-failure) starts `notify-failure@…`. That unit has default dependencies on `sysinit.target`, so starting it re-queues sysinit, which re-queues the daemon. During boot this loops until the start limits trip and the boot never reaches multi-user. A live switch to such a generation runs the loop once and settles, so the problem only shows on the next reboot.

gaia and pioneer run the 6.18 LTS kernel. On those hosts the aspect drops the daemon from `sysinit.target`. Nothing then starts the register unit either, and `sysctl.d/50-coredump.conf` keeps the classic pipe handler (`|systemd-coredump …`), so core dumps still land in the journal.

The condition reads the host's kernel version, so the override switches itself off once a host runs 7.1 or newer. Delete the aspect when no host runs an older kernel.
