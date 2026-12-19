# services.media — the media group (gid pinned: pods add it as a supplemental group), the library root and the persisted *arr state.
{...}: let
  media = import ./_media.nix;
in {
  den.aspects.services.media.nixos = {lib, ...}: {
    users.groups.media.gid = media.gid;
    cosmos.user.extraGroups = ["media"];
    systemd.tmpfiles.rules = ["d '${media.root}'  0775 root media - -"];
    cosmos.system.impermanence.persist.directories = [
      {
        directory = lib.removePrefix "/persist" media.arrStateDir;
        user = "root";
        group = "media";
        mode = "0770";
      }
    ];
  };
}
