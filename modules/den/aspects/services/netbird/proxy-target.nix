# services.netbird.proxy-target — follows netbird-proxy's changing mesh address on a host it forwards to.
{den, ...}: {
  den.aspects.services.netbird.proxy-target = {
    includes = with den.aspects.services; [netbird.client node-exporter den.policies.netbird-proxy-reporter];

    nixos = {
      config,
      lib,
      pkgs,
      netbird-proxy-reporter,
      ...
    }: let
      cfg = config.cosmos.services.netbird.client.proxy;
      dir = cfg.stateDir;

      # Uniform across the fleet (services/node-exporter.nix), so this host's port is the reporter's.
      metricsUrl = "http://${cfg.reporter}:${toString config.cosmos.services.node-exporter.port}/metrics?collect[]=textfile";

      follow = pkgs.writeShellApplication {
        name = "netbird-proxy-trust";
        runtimeInputs = with pkgs; [curl gnused coreutils systemd];
        text = ''
          cd ${dir}
          current="$(cat address 2>/dev/null || true)"

          # Any doubt keeps the current address: a reporter outage must not cut off a proxy that still works.
          if ! metrics="$(curl -fsSg --max-time 10 '${metricsUrl}')"; then
            echo "reporter unreachable; keeping ''${current:-nothing}"
            exit 0
          fi
          addr="$(sed -nE 's/^netbird_proxy_peer_info\{address="([0-9.]+)"\} 1$/\1/p' <<<"$metrics")"
          if [[ ! $addr =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
            echo "reporter names no single proxy peer; keeping ''${current:-nothing}"
            exit 0
          fi

          if [[ $addr != "$current" ]]; then
            printf 'set_real_ip_from %s;\nreal_ip_header X-Forwarded-For;\nreal_ip_recursive on;\n' "$addr" >nginx-realip.conf.tmp
            printf 'allow %s;\n' "$addr" >nginx-allow.conf.tmp
            printf '%s\n' "$addr" >address.tmp
            mv nginx-realip.conf.tmp nginx-realip.conf
            mv nginx-allow.conf.tmp nginx-allow.conf
            mv address.tmp address
            echo "netbird-proxy moved from ''${current:-nothing} to $addr"
            ${lib.optionalString config.services.nginx.enable "systemctl try-reload-or-restart nginx.service"}
            ${lib.optionalString (cfg.restartUnits != []) "systemctl try-restart ${lib.escapeShellArgs cfg.restartUnits}"}
          fi

          printf '# HELP netbird_proxy_trusted_info The netbird-proxy address this host trusts.\n# TYPE netbird_proxy_trusted_info gauge\nnetbird_proxy_trusted_info{address="%s"} 1\n' "$addr" >trusted.prom.tmp
          mv trusted.prom.tmp trusted.prom
        '';
      };
    in {
      assertions = [
        {
          assertion = lib.length netbird-proxy-reporter == 1;
          message = "services.netbird.proxy-target needs exactly one host with services.netbird; found ${toString (lib.length netbird-proxy-reporter)}.";
        }
      ];

      cosmos.services.netbird.client.proxy.reporter = lib.head (netbird-proxy-reporter ++ [null]);

      cosmos.system.impermanence.persist.directories = [
        {
          directory = dir;
          user = "root";
          group = "root";
          mode = "0755";
        }
      ];

      services.prometheus.exporters.node.extraFlags = ["--collector.textfile.directory=${dir}"];

      systemd.services.netbird-proxy-trust = {
        description = "Follow netbird-proxy's mesh address";
        serviceConfig = {
          Type = "oneshot";
          StateDirectory = "netbird-proxy-trust";
          StateDirectoryMode = "0755";
          ExecStart = lib.getExe follow;
        };
      };

      systemd.timers.netbird-proxy-trust = {
        description = "Periodic netbird-proxy address check";
        wantedBy = ["timers.target"];
        timerConfig = {
          OnBootSec = "1min";
          OnUnitActiveSec = "1min";
          Unit = "netbird-proxy-trust.service";
        };
      };
    };
  };
}
