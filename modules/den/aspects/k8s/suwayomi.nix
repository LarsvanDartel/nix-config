# k8s.suwayomi — manga server, gated by NetBird with HTTP basic auth, on endeavour's k3s.
{den, ...}: let
  stage = "test";
  live = stage == "live";

  edge = import ./_edge.nix;

  # The owner of both data dirs on the host.
  uid = 970;
  # server.conf's own port (and the one the host's download-retry timer calls): unset, the copied file wins.
  port = 8080;
in {
  den.aspects.k8s.suwayomi = {
    includes = [den.aspects.services.k3s];

    netbird-service = edge.testService "suwayomi";

    nixos.cosmos.k8s = {
      secrets.suwayomi.suwayomi.data.AUTH_PASSWORD.key = "keys/suwayomi/basic-auth-password";

      applications.suwayomi = {
        templates.webApp.suwayomi = {
          image = "ghcr.io/suwayomi/suwayomi-server:v2.4.2373-stable";
          inherit port;
          hostnames = [
            (
              if live
              then "suwayomi.lvdar.nl"
              else edge.testDomain "suwayomi"
            )
          ];
          runAs = {
            inherit uid;
            gid = uid;
          };
          envFrom = ["suwayomi"];

          volumes = {
            # The NixOS service's HOME is the state dir, so its data sits in the XDG path below it.
            data = {
              path =
                (
                  if live
                  then "/persist/var/lib/suwayomi-server"
                  else "/tank/k8s-test/suwayomi/data"
                )
                + "/.local/share/Tachidesk";
              mountPath = "/home/suwayomi/.local/share/Tachidesk";
            };
            # The copied server.conf holds this absolute downloadsPath, which the image has no env var for.
            downloads = {
              path =
                if live
                then "/persist/var/lib/suwayomi-downloads"
                else "/tank/k8s-test/suwayomi/downloads";
              mountPath = "/var/lib/suwayomi-downloads";
            };
          };

          env = {
            BIND_PORT = toString port;
            AUTH_MODE = "basic_auth";
            AUTH_USERNAME = "lvdar";

            # Without FlareSolverr, Cloudflare-protected sources show zero chapters instead of an error.
            FLARESOLVERR_ENABLED = "true";
            FLARESOLVERR_URL = "http://flaresolverr.flaresolverr.svc";

            DOWNLOAD_AS_CBZ = "true";
            # index.pb, not index.min.json (an "Outdated App" stub).
            EXTENSION_STORES = builtins.toJSON ["https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb"];
            # Would re-download Chromium on every start.
            KCEF_ENABLED = "false";
          };
        };
      };
    };
  };
}
