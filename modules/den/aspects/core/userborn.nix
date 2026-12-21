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

    # The legacy import runs while /var/lib/userborn is missing; persisted, it stays one-shot.
    cosmos.system.impermanence.persist.directories = ["/var/lib/userborn"];

    # Both are persisted bind mounts that need not be up yet; unordered, userborn writes beneath them.
    systemd.services = lib.genAttrs ["userborn" "userborn-import-legacy"] (_: {
      unitConfig.RequiresMountsFor = [passwordFilesLocation "/var/lib/userborn"];
    });
  };
}
