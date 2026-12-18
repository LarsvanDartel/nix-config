# core.coredump — keep systemd's pipe coredump handler on kernels too old for its socket daemon.
{...}: {
  den.aspects.core.coredump.nixos = {
    config,
    lib,
    ...
  }: let
    # coredumpd needs Linux 7.1's pidfd coredump info; below that it skips itself and the boot loops.
    # See docs/src/notes/core-coredump.md.
    socketless = lib.versionOlder config.boot.kernelPackages.kernel.version "7.1";
  in {
    imports = [
      {systemd.services.systemd-coredumpd.wantedBy = lib.mkIf socketless (lib.mkForce []);}
    ];
  };
}
