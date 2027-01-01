# services.blackbox — probes public names over one IP family at a time, for services.prometheus: browsers hide a broken IPv6 path.
{den, ...}: let
  # Hand-synced with the blackbox jobs in services/prometheus.nix.
  port = 9115;

  # Redirects are not followed: a login page on another host would be probed instead.
  http = family: {
    prober = "http";
    timeout = "10s";
    http = {
      preferred_ip_protocol = family;
      ip_protocol_fallback = false;
      follow_redirects = false;
      valid_status_codes = [200 301 302 303 307 308 401 403 404];
    };
  };
in {
  den.aspects.services.blackbox = {
    includes = [den.aspects.services.netbird.client];

    nixos = {pkgs, ...}: {
      services.prometheus.exporters.blackbox = {
        enable = true;
        inherit port;
        configFile = pkgs.writeText "blackbox.yml" (builtins.toJSON {
          modules = {
            http_ipv4 = http "ip4";
            http_ipv6 = http "ip6";
          };
        });
      };

      cosmos.services.netbird.client.exposedPorts = [port];
    };
  };
}
