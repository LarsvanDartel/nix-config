# services.ddns — publishes this host's public IPv4 as a DNS name.
{...}: {
  # Feeds gaia's crowdsec FQDN whitelist: a checked-in home address would drift into whitelisting
  # a stranger, and a ban on home black-holes WireGuard too.
  den.aspects.services.ddns.nixos = {
    config,
    lib,
    ...
  }: let
    inherit (lib.options) mkOption;
    inherit (lib.types) listOf str;

    cfg = config.cosmos.services.ddns;
  in {
    options.cosmos.services.ddns = {
      domains = mkOption {
        type = listOf str;
        default = ["home.lvdar.nl"];
        description = ''
          Names to point at this host's public address. The record does not have
          to exist first: cloudflare-dyndns creates it when get_record_id misses
          (updater.py), so the token needs create as well as edit — Zone:DNS:Edit
          covers both.
        '';
      };

      secret = mkOption {
        type = str;
        default = "keys/cloudflare/dns";
        description = ''
          sops key holding this host's Cloudflare token (Zone:DNS:Edit), the
          same one acme reads; each host's is scoped to its own source address.
        '';
      };
    };

    config = {
      sops.secrets.${cfg.secret} = {};

      # Every switch starts this, and one that restarts unbound leaves it without DNS: retry rather than
      # fail the deploy. RestartMode=direct keeps OnFailure off each retry; only the start limit alerts.
      systemd.services.cloudflare-dyndns = {
        wants = ["network-online.target"];
        after = ["network-online.target" "nss-lookup.target"];
        startLimitBurst = 3;
        startLimitIntervalSec = 300;
        serviceConfig = {
          Restart = "on-failure";
          RestartMode = "direct";
          RestartSec = "30s";
        };
      };

      services.cloudflare-dyndns = {
        enable = true;
        apiTokenFile = config.sops.secrets.${cfg.secret}.path;
        inherit (cfg) domains;
        ipv4 = true;
        # The v6 prefix rotates independently; crowdsec matches the v4 source.
        ipv6 = false;
        proxied = false;
        frequency = "*:0/15";
      };
    };
  };
}
