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

    # AppArmor checks the symlink target, and apparmor.d only names /etc; without these, PAM refuses every login.
    security.apparmor.includes = lib.mkIf (passwordFilesLocation != "/etc") (let
      shadow = "${passwordFilesLocation}/shadow r,\n";
    in
      {
        "abstractions/nameservice-strict.d/userborn" = "${passwordFilesLocation}/{passwd,group} r,\n";
        "abstractions/authentication.d/userborn" = shadow;
      }
      // lib.genAttrs (map (p: "local/${p}") ["unix-chkpwd" "sulogin" "systemd-userdbd" "systemd-userwork" "userdbctl" "lslogins"]) (_: shadow));
  };
}
