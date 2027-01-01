# k8s.lingarr — subtitle translation through OpenRouter, gated by NetBird, on endeavour's k3s.
{den, ...}: let
  stage = "live";
  live = stage == "live";

  edge = import ./_edge.nix;
  media = import ../services/_media.nix;

  # The owner of the data dir on the host (user lingarr, group media); pinned and declared so NixOS never reallocates it.
  uid = 947;
  inherit (media) gid;
  port = 9876;
  stateDir =
    if live
    then "${media.arrStateDir}/lingarr"
    else "/tank/k8s-test/lingarr/data";
  # The image's VOLUME; the database and keys live below it.
  configDir = "/app/config";
in {
  den.aspects.k8s.lingarr = {
    includes = [
      den.aspects.services.k3s
      den.aspects.services.media
    ];

    # Gated: lingarr has no login of its own.
    netbird-service = {host, ...}: {
      lingarr.targets = edge.targets {inherit host;};
    };

    kanidm-provision = edge.meshOrigin ["lingarr"] (import ../services/_netbird-groups.nix "netbird-lingarr");

    nixos = {
      cosmos.k8s = {
        secrets.lingarr.lingarr.data = {
          LOCAL_AI_API_KEY.key = "openrouter/api-key";
          RADARR_API_KEY.key = "radarr/api-key";
          SONARR_API_KEY.key = "sonarr/api-key";
        };

        isolation.lingarr = {
          edge = [port];
          to = {
            sonarr = [8989];
            radarr = [7878];
          };
          internet = true;
        };

        applications.lingarr.templates.webApp.lingarr = {
          image = "ghcr.io/lingarr-translate/lingarr:1.5.0";
          inherit port;
          hostnames = [
            (
              if live
              then "lingarr.lvdar.nl"
              else edge.testDomain "lingarr"
            )
          ];
          runAs = {inherit uid gid;};
          envFrom = ["lingarr"];

          volumes.data = {
            path = stateDir;
            mountPath = configDir;
          };

          # Settings below are written into lingarr's database on every start; UI edits revert on restart.
          env = {
            ASPNETCORE_URLS = "http://0.0.0.0:${toString port}";
            DB_CONNECTION = "sqlite";
            SQLITE_DB_PATH = "${configDir}/local.db";
            DB_HANGFIRE_SQLITE_PATH = "${configDir}/Hangfire.db";
            ENCRYPTION_KEYS = "${configDir}/keys";
            TELEMETRY_ENABLED = "false";
            # Hangfire workers across all queues, so media syncs share these slots.
            MAX_CONCURRENT_JOBS = "4";

            # "localai" = upstream's generic OpenAI-compatible client.
            SERVICE_TYPE = builtins.toJSON ["localai"];
            LOCAL_AI_ENDPOINT = "https://openrouter.ai/api/v1/chat/completions";
            LOCAL_AI_MODEL = "anthropic/claude-haiku-5.5";

            SOURCE_LANGUAGES = builtins.toJSON [
              {
                name = "English";
                code = "en";
              }
            ];
            TARGET_LANGUAGES = builtins.toJSON [
              {
                name = "Dutch";
                code = "nl";
              }
            ];

            SONARR_URL = "http://sonarr.sonarr.svc";
            RADARR_URL = "http://radarr.radarr.svc";
          };
        };
      };

      users.users.lingarr = {
        isSystemUser = true;
        inherit uid;
        group = "media";
      };
    };
  };
}
