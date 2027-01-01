# services.telstar-feed — tasks and server figures for telstar's screen, as files in Home Assistant's directory.
{den, ...}: {
  # Files, because the pod cannot reach this host: its LAN interface hangs off the host's own.
  den.aspects.services.telstar-feed = {
    includes = with den.aspects; [
      k8s.home-assistant
      k8s.taskchampion
      services.prometheus
    ];

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      # Hand-synced with the `command_line` sensors in k8s/home-assistant.nix.
      dir = "/persist/var/lib/home-assistant/feed";
      user = config.users.users.home-assistant.name;
      inherit (config.cosmos.services.prometheus) port alertmanagerPort;

      # An outage shows on the screen, as figures too old to draw, and has its own alerts.
      giveUp = what: ''{ echo "${what}; keeping the old file" >&2; exit 0; }'';
      publish = name: ''
        # Renamed into place: Home Assistant must never read half a file.
        mv ${dir}/${name}.json.new ${dir}/${name}.json
      '';

      tasks = pkgs.writeShellApplication {
        name = "telstar-tasks";
        runtimeInputs = [pkgs.taskwarrior3 pkgs.jq pkgs.coreutils];
        text = ''
          export TASKRC=$CREDENTIALS_DIRECTORY/taskrc TASKDATA=$STATE_DIRECTORY
          task sync >/dev/null || ${giveUp "no sync"}
          task +PENDING -WAITING -BLOCKED export \
            | jq -c '{at: (now | floor), tasks: map({description, due, start, priority, project, tags, urgency})}' \
              >${dir}/tasks.json.new
          ${publish "tasks"}
        '';
      };

      filesystems = ''{fstype!~"tmpfs|ramfs|overlay|vfat"}'';
      queries = {
        # One value per host.
        hosts = {
          up = ''up{job="node"}'';
          cpu = ''100 * (1 - avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m])))'';
          memory = "100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)";
          disk = "max by (instance) (100 * (1 - node_filesystem_avail_bytes${filesystems} / node_filesystem_size_bytes${filesystems}))";
        };
        single = {
          pods = ''sum(kube_pod_status_phase{phase="Running"})'';
          watts = "max(ipmi_dcmi_power_consumption_watts)";
          kwh = "max(avg_over_time(ipmi_dcmi_power_consumption_watts[24h])) * 24 / 1000";
          backup = ''min(node_systemd_timer_last_trigger_seconds{name="restic-backups-stardust.timer"})'';
          mediaFree = ''max(node_filesystem_avail_bytes{instance="endeavour", mountpoint="/tank/media"})'';
          received = ''sum(increase(node_network_receive_bytes_total{instance="endeavour", device="eno1"}[24h]))'';
          blocked = "sum(cs_active_decisions)";
        };
      };
      servers = pkgs.writeShellApplication {
        name = "telstar-servers";
        runtimeInputs = [pkgs.curl pkgs.jq pkgs.coreutils];
        text = ''
          query() {
            curl -sSf -m 10 --get http://127.0.0.1:${toString port}/api/v1/query --data-urlencode "query=$1"
          }
          # Not `collect || …`: that turns `set -e` off inside, and a failed query would go unnoticed.
          collect() (
            set -e
            jq -n '{at: (now | floor)}'
            curl -sSf -m 10 "http://127.0.0.1:${toString alertmanagerPort}/api/v2/alerts?active=true&silenced=false&inhibited=false" \
              | jq '{alerts: map(.annotations.summary)}'
            ${lib.concatStrings (lib.mapAttrsToList (name: query: ''
              query ${lib.escapeShellArg query} \
                | jq '{${name}: (.data.result | map({(.metric.instance): (.value[1] | tonumber)}) | add // {})}'
            '')
            queries.hosts)}
            ${lib.concatStrings (lib.mapAttrsToList (name: query: ''
              query ${lib.escapeShellArg query} | jq '{${name}: (.data.result[0].value[1] // "0" | tonumber)}'
            '')
            queries.single)}
          )
          set +e
          collect >"$RUNTIME_DIRECTORY/parts"
          collected=$?
          set -e
          [[ $collected == 0 ]] || ${giveUp "Prometheus or Alertmanager did not answer"}
          jq -cs add "$RUNTIME_DIRECTORY/parts" >${dir}/servers.json.new
          ${publish "servers"}
        '';
      };

      unit = description: package: extra: {
        inherit description;
        serviceConfig =
          {
            Type = "oneshot";
            User = user;
            ExecStart = lib.getExe package;
            TimeoutStartSec = "3min";
            ReadWritePaths = [dir];

            CapabilityBoundingSet = [""];
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectHome = true;
            ProtectSystem = "strict";
          }
          // extra;
      };
    in {
      sops = {
        secrets = {
          "taskwarrior/client-id".sopsFile = config.cosmos.security.sops.commonFile;
          # The same value as in hosts/voyager.
          "taskwarrior/encryption-secret" = {};
        };
        templates."telstar-feed-taskrc".content = ''
          sync.server.url=http://${config.cosmos.k8s.nodeAddress}:10222
          sync.server.client_id=${config.sops.placeholder."taskwarrior/client-id"}
          sync.encryption_secret=${config.sops.placeholder."taskwarrior/encryption-secret"}
          verbose=nothing
          confirmation=no
          # voyager adds the next task of a series; two replicas would both add it.
          recurrence=off
        '';
      };

      systemd = {
        tmpfiles.rules = ["d ${dir} 0750 ${user} ${user} - -"];

        services = {
          telstar-tasks = unit "Write the open tasks for telstar's screen" tasks {
            LoadCredential = ["taskrc:${config.sops.templates."telstar-feed-taskrc".path}"];
            # Not persisted: an empty replica fetches everything again.
            StateDirectory = "telstar-tasks";
            StateDirectoryMode = "0700";
          };
          telstar-servers = unit "Write the servers' figures for telstar's screen" servers {
            RuntimeDirectory = "telstar-servers";
          };
        };

        timers = {
          telstar-tasks = {
            wantedBy = ["timers.target"];
            timerConfig.OnCalendar = "*:0/5";
          };
          telstar-servers = {
            wantedBy = ["timers.target"];
            timerConfig = {
              OnCalendar = "minutely";
              AccuracySec = "5s";
            };
          };
        };
      };
    };
  };
}
