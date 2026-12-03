# home.opencloud — cloud.lvdar.nl mounted at ~/OpenCloud by rclone; files download when opened and upload on save.
{...}: {
  den.aspects.home.opencloud.homeManager = {
    config,
    osConfig,
    ...
  }: {
    # An OpenCloud App Token (account settings → App Tokens); WebDAV cannot do the kanidm OIDC login.
    sops.secrets."keys/opencloud/app-token".sopsFile = osConfig.sops.defaultSopsFile;

    programs.rclone = {
      enable = true;
      remotes.opencloud = {
        config = {
          type = "webdav";
          url = "https://cloud.lvdar.nl/remote.php/webdav";
          vendor = "infinitescale";
          user = "lvdar@lvdar.nl";
        };
        # `rclone config update` obscures it on the way into rclone.conf.
        secrets.pass = config.sops.secrets."keys/opencloud/app-token".path;

        mounts."" = {
          enable = true;
          mountPoint = "${config.home.homeDirectory}/OpenCloud";
          options = {
            vfs-cache-max-age = "720h";
            vfs-cache-max-size = "10G";
          };
        };
      };
    };

    # Edits wait here until uploaded; a wiped cache loses them.
    cosmos.system.impermanence.persist.directories = [".cache/rclone"];
  };
}
