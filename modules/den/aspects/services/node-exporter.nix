# services.node-exporter — host metrics, scraped over the mesh.
{
  den,
  inputs,
  ...
}: let
  # The scrape-target entry must be static (see services/prometheus.nix).
  defaultPort = 9500;
in {
  # Not on voyager: a sleeping laptop would sit permanently "target down".
  den.aspects.services.node-exporter = {
    includes = [den.aspects.services.netbird.client];

    scrape-target = {host, ...}: {
      job = "node";
      instance = host.name;
      port = defaultPort;
    };

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.types) port listOf str;

      cfg = config.cosmos.services.node-exporter;

      # Feeds DeployBehind and NixpkgsStale (services/prometheus.nix). A store path, so the
      # exporter restarts with every deploy and never reports a stale revision.
      buildInfo = pkgs.writeTextDir "build.prom" ''
        # HELP nixos_configuration_info The nix-config revision this generation was built from.
        # TYPE nixos_configuration_info gauge
        nixos_configuration_info{revision="${config.system.configurationRevision}"} 1
        # HELP nixos_nixpkgs_last_modified_seconds Commit time of the nixpkgs this generation was built from.
        # TYPE nixos_nixpkgs_last_modified_seconds gauge
        nixos_nixpkgs_last_modified_seconds ${toString inputs.nixpkgs.lastModified}
      '';
    in {
      options.cosmos.services.node-exporter = {
        port = mkOption {
          type = port;
          default = defaultPort;
          description = ''
            Not 9100: opencloud binds it on endeavour's loopback, and node_exporter
            binds 0.0.0.0. Uniform across the fleet so the scrape config stays one line.
          '';
        };

        collectors = mkOption {
          type = listOf str;
          default = ["systemd"];
          description = "Collectors on top of the defaults; systemd exports node_systemd_unit_state for the failed-unit alerts.";
        };
      };

      config = {
        services.prometheus.exporters.node = {
          enable = true;
          inherit (cfg) port;
          enabledCollectors = cfg.collectors;
          extraFlags = ["--collector.textfile.directory=${buildInfo}"];

          # Firewalled to the mesh; the mesh address is unknown at eval time.
          openFirewall = false;
        };

        cosmos.services.netbird.client.exposedPorts = [cfg.port];
      };
    };
  };
}
