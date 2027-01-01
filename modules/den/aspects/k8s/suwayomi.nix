# k8s.suwayomi — manga server, gated by NetBird with HTTP basic auth, on endeavour's k3s.
{den, ...}: let
  stage = "live";
  live = stage == "live";

  edge = import ./_edge.nix;

  # The owner of both data dirs on the host; pinned now that no NixOS module declares it.
  uid = 970;
  stateDir = "/persist/var/lib/suwayomi-server";
  downloadsDir = "/persist/var/lib/suwayomi-downloads";
  # Set through BIND_PORT, or server.conf's own value wins; also the helper NodePort the retry timer calls.
  port = 8080;
in {
  den.aspects.k8s.suwayomi = {
    includes = [den.aspects.services.k3s];

    # Gated: basic auth is its only login.
    netbird-service = {host, ...}: {
      suwayomi.targets = edge.targets {inherit host;};
    };

    kanidm-provision = edge.meshOrigin ["suwayomi"] (import ../services/_netbird-groups.nix "netbird-suwayomi");

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      secret = config.sops.secrets."suwayomi/basic-auth-password".path;
      api = "http://${config.cosmos.k8s.nodeAddress}:${toString port}/api/graphql";
    in {
      cosmos.k8s = {
        secrets.suwayomi.suwayomi.data.AUTH_PASSWORD = {
          key = "suwayomi/basic-auth-password";
          generate = {
            rule = "alnum";
            length = 32;
          };
        };

        isolation.suwayomi = {
          edge = [port];
          to.flaresolverr = [8191];
          internet = true;
        };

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
                    then stateDir
                    else "/tank/k8s-test/suwayomi/data"
                  )
                  + "/.local/share/Tachidesk";
                mountPath = "/home/suwayomi/.local/share/Tachidesk";
              };
              # The copied server.conf holds this absolute downloadsPath, which the image has no env var for.
              downloads = {
                path =
                  if live
                  then downloadsDir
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

          # The host's download-retry timer calls the API here, over the mesh address.
          resources.services.suwayomi-host.spec = {
            type = "NodePort";
            externalTrafficPolicy = "Local";
            selector."app.kubernetes.io/name" = "suwayomi";
            ports.http = {
              inherit port;
              targetPort = port;
              nodePort = port;
            };
          };
        };
      };

      users = lib.mkIf live {
        users.suwayomi = {
          isSystemUser = true;
          inherit uid;
          group = "suwayomi";
        };
        groups.suwayomi.gid = uid;
      };

      # Downloads are 0750 suwayomi; the primary user reads them through ~/manga.
      cosmos.user.extraGroups = lib.optional live "suwayomi";
      systemd.tmpfiles.rules = lib.optional live "L+ /home/${config.cosmos.user.name}/manga - - - - ${downloadsDir}";

      sops.secrets."suwayomi/basic-auth-password" = lib.mkIf live {owner = "suwayomi";};

      # Comick's CDN 429s bursts and the downloader parks chapters as ERROR after three tries;
      # only a dequeue resets the counter, so sweep ERROR entries out and re-enqueue them.
      systemd.services.suwayomi-download-retry = lib.mkIf live {
        description = "Re-queue suwayomi chapter downloads that failed on HTTP 429";
        path = [pkgs.curl pkgs.jq pkgs.gawk];
        serviceConfig = {
          Type = "oneshot";
          User = "suwayomi";
          Group = "suwayomi";
        };
        script = ''
          set -euo pipefail

          state="${stateDir}/download-retry.state"
          auth=(--user "lvdar:$(cat ${secret})")

          gql() {
            curl -sf "''${auth[@]}" "${api}" \
              -H 'Content-Type: application/json' --data-binary "$1"
          }

          # A server that is still starting is not an error worth reporting.
          queue=$(gql '{"query":"{ downloadStatus { queue { chapter { id } state } } }"}') || exit 0
          failed=$(printf '%s' "$queue" |
            jq -r '.data.downloadStatus.queue[]? | select(.state == "ERROR") | .chapter.id')
          [ -n "$failed" ] || exit 0

          touch "$state"
          next=""
          retry=""
          for id in $failed; do
            n=$(awk -v i="$id" '$1 == i { print $2 }' "$state")
            n=''${n:-0}
            if [ "$n" -ge 20 ]; then
              echo "chapter $id has failed $n sweeps; leaving it alone"
              next="$next$id $n"$'\n'
              continue
            fi
            next="$next$id $((n + 1))"$'\n'
            if [ -z "$retry" ]; then retry="$id"; else retry="$retry,$id"; fi
          done
          printf '%s' "$next" > "$state"
          [ -n "$retry" ] || exit 0

          gql "{\"query\":\"mutation { dequeueChapterDownloads(input:{ids:[$retry]}) { clientMutationId } }\"}" > /dev/null
          gql "{\"query\":\"mutation { enqueueChapterDownloads(input:{ids:[$retry]}) { clientMutationId } }\"}" > /dev/null
          echo "re-queued chapter(s): $retry"
        '';
      };

      systemd.timers.suwayomi-download-retry = lib.mkIf live {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnBootSec = "5min";
          OnUnitActiveSec = "2min";
        };
      };
    };
  };
}
