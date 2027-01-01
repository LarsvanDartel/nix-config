# _crowdsec — NixOS module that feeds one container's logs to the host's crowdsec agent, through Loki.
{
  # Null takes the container of that name in every namespace.
  namespace ? null,
  container,
  collection,
  # The program name the collection's parser filters on.
  type,
}: {
  config,
  lib,
  ...
}: {
  # Loki, not the log files: they are 0600 and crowdsec is a DynamicUser that no ACL can name at boot.
  services.crowdsec = lib.mkIf config.services.crowdsec.enable {
    hub.collections = [collection];
    settings.acquisitions = [
      {
        source = "loki";
        url = "http://127.0.0.1:${toString config.cosmos.services.loki.port}";
        query = ''{${lib.optionalString (namespace != null) ''namespace="${namespace}",''}container="${container}"}'';
        wait_for_ready = "120s";
        labels = {inherit type;};
      }
    ];
  };

  systemd.services.crowdsec = lib.mkIf config.services.crowdsec.enable {
    after = ["loki.service"];
    wants = ["loki.service"];
  };
}
