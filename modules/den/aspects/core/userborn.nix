# core.userborn — userborn manages users and groups in place of the perl activation script.
{...}: {
  den.aspects.core.userborn.nixos = {
    config,
    lib,
    ...
  }: let
    inherit (config.services.userborn) passwordFilesLocation;
  in {
    services.userborn = {
      enable = true;
      # The databases are the uid/gid allocation; on a rolled-back root /etc would lose them every boot.
      passwordFilesLocation = lib.mkIf config.cosmos.system.impermanence.active "/var/lib/nixos";
    };

    # Never persist /var/lib/userborn: the legacy import of uid-map runs only while it is missing.
    # The import is idempotent, so rerunning it on every boot is harmless.
    systemd.services = lib.genAttrs ["userborn" "userborn-import-legacy"] (_: {
      unitConfig.RequiresMountsFor = lib.unique [passwordFilesLocation "/var/lib/nixos"];
    });
  };
}
