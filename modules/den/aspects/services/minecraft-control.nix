# services.minecraft.control — web page to run the Minecraft servers, gated by kanidm through netbird-proxy.
{den, ...}: let
  defaultPort = 8086;
in {
  den.aspects.services.minecraft.control = {
    includes = [den.aspects.services.minecraft den.aspects.services.nginx];

    # Gated: the console grants `op`/`ban`/`stop`, so the kanidm group is server administration by design.
    netbird-service = {host, ...}: {
      minecraft-control = {
        domain = "minecraft.lvdar.nl";
        targets = [
          {
            peer = host.name;
            port = defaultPort;
          }
        ];
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.types) attrsOf ints listOf port str;

      cfg = config.cosmos.services.minecraft.control;

      user = "minecraft-control";
      systemctl = "${config.systemd.package}/bin/systemctl";

      minecraft = config.cosmos.services.minecraft;
      servers = lib.attrNames minecraft.servers;
      unit = server: "minecraft-server-${server}.service";

      # nix-minecraft's systemd-socket console (0660 minecraft:minecraft).
      fifo = server: "/run/minecraft/${server}.stdin";

      # Not the journal: reading it needs systemd-journal/adm, i.e. every log.
      logFile = server: "${minecraft.dataDir}/${server}/logs/latest.log";

      # tmpfs, so a pending flag never survives a reboot.
      flagDir = "/run/minecraft-control";
      flag = server: verb: "${flagDir}/${verb}-${server}";

      # Desired state, not on tmpfs: present = "meant to be down". Otherwise switch-to-configuration
      # restarts stopped servers on every deploy; `systemctl disable` does not help.
      stateDir = "/var/lib/minecraft-control";
      stopped = server: "${stateDir}/${server}.stopped";

      script = name: text:
        pkgs.writeShellApplication {
          inherit name text;
          runtimeInputs = [pkgs.coreutils pkgs.jq config.systemd.package];
        };

      # Status ping only: `mcstatus <addr> json` also runs the disabled query and waits out a UDP timeout.
      players = pkgs.writers.writePython3Bin "mc-players" {
        libraries = [pkgs.python3Packages.mcstatus];
      } (builtins.readFile ./_minecraft-control/players.py);

      # Root acts only on start/stop, via fixed flag files: no request data reaches these. Everything
      # else runs as group `minecraft` (console FIFO, log); keep it that way.
      lifecycle = server: verb:
        script "mc-${verb}-${server}" ''
          touch ${flag server verb}
        '';

      info = server:
        script "mc-info-${server}" ''
          state="$(systemctl is-active ${unit server} || true)"

          # systemctl prints "[not set]" for a stopped unit rather than 0, and
          # accounting is only guaranteed while the cgroup exists.
          prop() {
            v="$(systemctl show ${unit server} -p "$1" --value)"
            case "$v" in ''' | "[not set]" | infinity) echo null ;; *) echo "$v" ;; esac
          }

          # Prints "null" rather than failing, so a loading world never becomes an HTTP error.
          players=null
          if [ "$state" = active ]; then
            players="$(${lib.getExe players} ${toString minecraft.servers.${server}.port})"
            [ -n "$players" ] || players=null
          fi

          jq -n \
            --arg state "$state" \
            --argjson memory "$(prop MemoryCurrent)" \
            --argjson cpuNs "$(prop CPUUsageNSec)" \
            --argjson tasks "$(prop TasksCurrent)" \
            --argjson players "$players" \
            --argjson cpus "$(nproc)" \
            '{$state, $memory, $cpuNs, $tasks, $players, $cpus}'
        '';

      logs = server:
        script "mc-logs-${server}" ''
          # Missing is normal: a server that has never started has no log yet.
          tail -n ${toString cfg.logLines} \
            ${logFile server} 2>/dev/null || true
        '';

      # The only hook taking input — any server command, `op` included. The
      # input is only ever passed to printf as quoted data.
      command = server:
        script "mc-cmd-${server}" ''
          # First line only: embedded newlines would be several console commands from one request.
          cmd="$(printf '%s' "''${1-}" | head -n1 | tr -d '\r')"

          if [ -z "$cmd" ]; then
            echo "nothing to send"
            exit 0
          fi

          if ! systemctl is-active --quiet ${unit server}; then
            echo "server is not running"
            exit 0
          fi

          # Opening a FIFO for writing blocks until a reader exists; a server that died since the check
          # would hang the request until webhook's own timeout. tee lets timeout own that.
          if printf '%s\n' "$cmd" \
            | timeout 5 tee ${fifo server} >/dev/null; then
            echo "sent"
          else
            echo "the console did not accept it"
          fi
        '';

      lifecycleVerbs = ["start" "stop"];

      # The hook verbs; the nginx location regex is built from these names.
      hookScripts = server:
        {
          info = {script = info server;};
          logs = {script = logs server;};
          cmd = {
            script = command server;
            takesBody = true;
          };
        }
        // lib.genAttrs lifecycleVerbs (verb: {script = lifecycle server verb;});
      verbs = lib.attrNames (hookScripts "");

      scripts = lib.listToAttrs (lib.concatMap (server:
          lib.mapAttrsToList (verb: lib.nameValuePair "${verb}-${server}") (hookScripts server))
        servers);

      hooks =
        lib.mapAttrs (_: h:
          {
            execute-command = lib.getExe h.script;
            command-working-directory = "/tmp";
            include-command-output-in-response = true;
          }
          // lib.optionalAttrs (h.takesBody or false) {
            # Raw body, not JSON: avoids escaping disagreements with the sender.
            pass-arguments-to-command = [{source = "raw-request-body";}];
          })
        scripts;

      # Path units, not sudo (execWheelOnly refuses non-wheel users at exec) or polkit (off on headless hosts).
      forActions = f:
        lib.listToAttrs (lib.concatMap (server:
            map (verb: lib.nameValuePair "mc-${verb}-${server}" (f server verb)) lifecycleVerbs)
          servers);

      # Dashes are not legal in nginx variable names.
      mayVar = server: "mc_may_${lib.replaceStrings ["-"] ["_"] server}";

      # netbird drops group labels containing commas, so the comma-or-end anchor is an exact
      # membership test. `default 0` is the safety property: anything unmatched is refused.
      groupMaps =
        lib.concatMapStringsSep "\n" (server: ''
          map $http_x_netbird_groups ${"$" + mayVar server} {
            default 0;
          ${lib.concatMapStringsSep "\n" (g: ''"~(^|,)${g}(,|$)" 1;'') (cfg.access.${server} or [])}
          }
        '')
        servers;

      # index.html carries no nix interpolation on purpose.
      root = pkgs.runCommand "minecraft-control-page" {} ''
        mkdir -p $out
        cp ${./_minecraft-control/index.html} $out/index.html
        cp ${pkgs.writeText "servers.json" (builtins.toJSON servers)} \
          $out/servers.json
      '';
    in {
      options.cosmos.services.minecraft.control = {
        access = mkOption {
          type = attrsOf (listOf str);
          default = lib.genAttrs servers (_: ["netbird-minecraft-control"]);
          defaultText = "every server, to netbird-minecraft-control";
          example = {
            smp = ["netbird-minecraft-smp" "netbird-minecraft-control"];
            hardcore = ["netbird-minecraft-control"];
          };
          description = ''
            Kanidm groups that may drive each server, matched against X-NetBird-Groups.
            A server missing here is refused, including its log and player count.
          '';
        };

        logLines = mkOption {
          type = ints.positive;
          default = 300;
          description = ''
            Lines of each server's `latest.log` the page shows, raw: join lines carry player IP addresses.
          '';
        };

        port = mkOption {
          type = port;
          default = defaultPort;
          description = "nginx port serving the page and API. Not 8080 (suwayomi's helper NodePort).";
        };

        webhookPort = mkOption {
          type = port;
          default = 9010;
          description = "webhook's loopback port; never published, since the identity gate lives at the edge.";
        };
      };

      config = {
        assertions = [
          {
            assertion = config.cosmos.services.netbird.client.proxy.reporter != null;
            message = "minecraft-control accepts only netbird-proxy: include services.netbird.proxy-target.";
          }
        ];

        cosmos.services.netbird.client.exposedPorts = [cfg.port];

        users.users.${user} = {
          isSystemUser = true;
          group = user;
        };
        users.groups.${user} = {};

        services.webhook = {
          enable = true;
          inherit user;
          group = user;
          ip = "127.0.0.1";
          port = cfg.webhookPort;
          inherit hooks;
        };

        systemd.tmpfiles.settings."10-minecraft-control" = {
          ${flagDir}.d = {
            inherit user;
            group = user;
            mode = "0700";
          };

          # Root-owned: the unprivileged side must not pin a server down.
          ${stateDir}.d = {
            user = "root";
            group = "root";
            mode = "0755";
          };
        };

        cosmos.system.impermanence.persist.directories = [
          {
            directory = stateDir;
            user = "root";
            group = "root";
            mode = "0755";
          }
        ];

        # The service deletes the flag first so the path unit re-arms; systemd
        # holding the path unit inactive meanwhile prevents stacked requests.
        systemd.paths = forActions (server: verb: {
          description = "Watch for a request to ${verb} the ${server} Minecraft server";
          wantedBy = ["multi-user.target"];
          pathConfig = {
            PathExists = flag server verb;
            Unit = "mc-${verb}-${server}.service";
          };
        });

        systemd.services =
          {
            # Broader than needed (also world data access), but the
            # alternatives — journal groups or file-based RPC — are worse.
            webhook.serviceConfig.SupplementaryGroups = ["minecraft"];
          }
          # Makes a stop outlast a deploy; also governs manual `systemctl start`.
          // lib.listToAttrs (map (server:
              lib.nameValuePair "minecraft-server-${server}" {
                unitConfig.ConditionPathExists = "!${stopped server}";
              })
            servers)
          // forActions (server: verb: {
            description = "${verb} the ${server} Minecraft server on request";
            serviceConfig = {
              Type = "oneshot";
              ExecStartPre =
                [
                  "${pkgs.coreutils}/bin/rm -f ${flag server verb}"
                ]
                # Record intent first so a crash can't lose a stop.
                ++ (
                  if verb == "stop"
                  then ["${pkgs.coreutils}/bin/touch ${stopped server}"]
                  else ["${pkgs.coreutils}/bin/rm -f ${stopped server}"]
                );
              ExecStart = "${systemctl} ${verb} ${unit server}";
              # Must exceed nix-minecraft's TimeoutStopSec=75s world save.
              TimeoutStartSec = 180;
            };
          });

        services.nginx.virtualHosts."minecraft-control" = {
          listen = [
            {
              # Not loopback: netbird-proxy on gaia dials endeavour:<port>.
              addr = "0.0.0.0";
              inherit (cfg) port;
            }
          ];

          # NOT gated by the wt0 firewall: the NetBird policy is All -> All, so any peer could bypass
          # gaia's kanidm gate and spoof identity headers. Hence this vhost must never get proxyRealIp.
          extraConfig = ''
            ${config.cosmos.services.netbird.client.proxyAllow}
            deny all;
          '';

          # Per-server authorisation is here, not in the hooks: the only path
          # to webhook, and a default-0 `map` fails closed.
          locations =
            {
              "/" = {
                inherit root;
                index = "index.html";
              };

              # Plain text, not JSON: display names may contain quotes.
              "= /whoami".extraConfig = ''
                default_type text/plain;
                return 200 "$http_x_netbird_user\n$http_x_netbird_groups\n";
              '';

              # Refuses unknown hooks; real ones match the regex locations.
              "/hooks/".extraConfig = "return 403;";
            }
            // lib.listToAttrs (map (server:
                lib.nameValuePair
                "~ ^/hooks/(${lib.concatStringsSep "|" verbs})-${server}$" {
                  # No URI part: nginx forbids one in a regex location.
                  proxyPass = "http://127.0.0.1:${toString cfg.webhookPort}";
                  extraConfig = ''
                    if (${"$" + mayVar server} = 0) { return 403; }
                  '';
                })
              servers);
        };

        # Maps must live in the http block.
        services.nginx.appendHttpConfig = groupMaps;
      };
    };
  };
}
