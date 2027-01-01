# services.tls-front — nginx ending TLS for the services outside k8s whose names gaia passes through unopened.
{den, ...}: let
  # gaia's `tls-passthrough` entries for these names point here.
  port = 8122;
in {
  den.aspects.services.tls-front = {
    includes = with den.aspects.services; [nginx netbird.client app-ingress];

    nixos = {
      config,
      lib,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.types) attrsOf str;

      cfg = config.cosmos.services.tls-front;
      gaia = den.hosts.x86_64-linux.gaia.meshAddress;
    in {
      options.cosmos.services.tls-front = mkOption {
        type = attrsOf str;
        default = {};
        description = "Hostname → the local URL it is forwarded to, each with its own certificate.";
      };

      config = {
        cosmos.services.netbird.client.exposedPorts = [port];

        cosmos.services.app-ingress.names = lib.mapAttrs (_: _: {https = "127.0.0.1:${toString port}";}) cfg;

        security.acme.certs = lib.mapAttrs (_: _: {}) cfg;

        services.nginx.virtualHosts =
          lib.mapAttrs (name: upstream: {
            onlySSL = true;
            useACMEHost = name;
            listen = [
              {
                addr = "0.0.0.0";
                inherit port;
                ssl = true;
                proxyProtocol = true;
              }
            ];
            locations."/" = {
              proxyPass = upstream;
              proxyWebsockets = true;
              # Written out, so a client's own X-Forwarded-For never reaches the service.
              recommendedProxySettings = false;
              extraConfig = ''
                proxy_set_header Host $host;
                proxy_set_header X-Real-IP $remote_addr;
                proxy_set_header X-Forwarded-For $remote_addr;
                proxy_set_header X-Forwarded-Host $host;
                proxy_set_header X-Forwarded-Proto https;
                proxy_set_header X-Forwarded-Server $hostname;
              '';
            };
            extraConfig = ''
              set_real_ip_from ${gaia};
              set_real_ip_from ${config.cosmos.services.app-ingress.localSource};
              real_ip_header proxy_protocol;
              client_max_body_size 0;
              proxy_request_buffering off;
              proxy_buffering off;
              proxy_read_timeout 1d;
            '';
          })
          cfg;
      };
    };
  };
}
