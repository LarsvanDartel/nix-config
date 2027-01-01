# services.grafana — dashboards over this host's prometheus, behind its own kanidm OIDC client.
{den, ...}: let
  edge = import ../k8s/_edge.nix;

  defaultPort = 3000;
  # A constant, not the option: the mesh-dns-record entry must be static or `{host, ...}:`.
  defaultDomain = "grafana.lvdar.nl";
  # nginx's TLS port, which Envoy's mesh listener forwards the name to.
  tlsPort = 8124;
in {
  den.aspects.services.grafana = {
    includes = with den.aspects.services; [netbird.client nginx app-ingress prometheus loki];

    mesh-dns-record = edge.meshDns [defaultDomain];

    kanidm-provision = {config, ...}: let
      cfg = config.cosmos.services.grafana;
    in {
      groups = {
        grafana-users = {
          overwriteMembers = false;
          members = ["lvdar"];
        };
        grafana-admin.members = ["lvdar"];
      };
      oauth2.grafana = {
        displayName = "Grafana";
        # kanidm matches redirect URIs strictly.
        originUrl = ["https://${cfg.domain}/login/generic_oauth"];
        originLanding = "https://${cfg.domain}";
        basicSecret = "grafana/oauth-client-secret";
        preferShortUsername = true;
        scopeMaps.grafana-users = ["openid" "profile" "email"];
        claimMaps.grafana_role = {
          joinType = "array";
          valuesByGroup = {
            grafana-users = ["Viewer"];
            grafana-admin = ["Admin"];
          };
        };
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.types) port str;

      cfg = config.cosmos.services.grafana;
      prom = config.cosmos.services.prometheus;
      loki = config.cosmos.services.loki;
      grafanaVersion = config.services.grafana.package.version;

      dashboardDir = pkgs.linkFarm "grafana-dashboards" (
        lib.mapAttrsToList (name: d: {
          inherit name;
          path = pkgs.writeText name (builtins.toJSON d);
        })
        (import ./_grafana/dashboards.nix {inherit lib;})
      );
    in {
      options.cosmos.services.grafana = {
        port = mkOption {
          type = port;
          default = defaultPort;
        };

        domain = mkOption {
          type = str;
          default = defaultDomain;
          readOnly = true;
          description = "Its mesh-only name.";
        };

        authDomain = mkOption {
          type = str;
          default = "auth.lvdar.nl";
          description = "kanidm's public origin.";
        };
      };

      config = {
        sops.secrets = {
          "grafana/oauth-client-secret" = {
            owner = "grafana";
          };
          # Encrypts datasource credentials in grafana's DB; losing it loses
          # them, so it is generated once and kept, not derived.
          "grafana/secret-key" = {
            owner = "grafana";
            generate = {
              rule = "alnum";
              length = 32;
            };
          };
          # Grafana ships admin/admin and this is published. Read only when the admin is created;
          # change it later with `grafana cli admin reset-admin-password`.
          "grafana/admin-password" = {
            owner = "grafana";
            generate = {
              rule = "alnum";
              length = 32;
            };
          };
        };

        cosmos.system.impermanence.persist.directories = [
          {
            directory = "/var/lib/grafana";
            user = "grafana";
            group = "grafana";
            mode = "0750";
          }
        ];

        # Envoy passes the connection here, as NodePort 443 holds the mesh address; 8124 is closed to the LAN.
        services.nginx.virtualHosts.${cfg.domain} = {
          onlySSL = true;
          useACMEHost = cfg.domain;
          listen = [
            {
              addr = "0.0.0.0";
              port = tlsPort;
              ssl = true;
            }
          ];
          locations."/" = {
            proxyPass = "http://127.0.0.1:${toString cfg.port}";
            proxyWebsockets = true;
          };
        };
        cosmos.services.app-ingress.names.${cfg.domain} = {
          exposure = "mesh";
          https = "127.0.0.1:${toString tlsPort}";
        };
        # The resolvers answer the name themselves and would hide the challenge record.
        security.acme.certs.${cfg.domain}.dnsResolver = "1.1.1.1:53";

        # Envoy reaches it through a Service of its own; not through nixidy, as Argo CD ignores EndpointSlices.
        services.k3s.manifests.grafana.content = [
          {
            apiVersion = "v1";
            kind = "Service";
            metadata = {
              name = "grafana";
              namespace = "envoy-gateway-system";
            };
            spec.ports = [{port = tlsPort;}];
          }
          {
            apiVersion = "discovery.k8s.io/v1";
            kind = "EndpointSlice";
            metadata = {
              name = "grafana";
              namespace = "envoy-gateway-system";
              labels."kubernetes.io/service-name" = "grafana";
            };
            addressType = "IPv4";
            ports = [{port = tlsPort;}];
            # The LAN address: Cilium does not count wt0's as the host.
            endpoints = [{addresses = [config.cosmos.k8s.lanAddress];}];
          }
        ];
        cosmos.k8s.isolation.envoy-gateway.host = [tlsPort];
        cosmos.k8s.applications.grafana = {
          namespace = "envoy-gateway-system";
          createNamespace = false;
          yamls = [
            (builtins.toJSON {
              apiVersion = "gateway.networking.k8s.io/v1";
              kind = "TLSRoute";
              metadata = {
                name = "grafana";
                namespace = "envoy-gateway-system";
              };
              spec = {
                parentRefs = [(edge.parentRef // {sectionName = "mesh";})];
                hostnames = [cfg.domain];
                rules = [
                  {
                    backendRefs = [
                      {
                        name = "grafana";
                        port = tlsPort;
                      }
                    ];
                  }
                ];
              };
            })
          ];
        };

        services.grafana = {
          enable = true;

          settings = {
            server = {
              http_addr = "127.0.0.1";
              http_port = cfg.port;
              # Absolute and https: kanidm's strict redirect matching rejects
              # the callback otherwise.
              root_url = "https://${cfg.domain}";
            };

            # Only feeds the catalog's update badges, and logs every ~100 s.
            analytics.check_for_plugin_updates = false;

            # Feeds only usage reporting (off) and the unscraped grafana_stat_*
            # gauges, and every run rebuilds the search indexes to count them.
            metrics.disable_total_stats = true;

            # Without an overrides file the dashboards page's quota banner 501s and logs an error
            # per visit. Empty means the default limit.
            unified_storage.overrides_path =
              lib.warnIf (grafanaVersion != "13.4.1") ''
                modules/den/aspects/services/grafana.nix: nixpkgs' grafana is now ${grafanaVersion}.
                Check whether /dashboards still requests quotas.grafana.app usage without an overrides file; drop overrides_path or bump this guard.
              ''
              "${pkgs.writeText "grafana-overrides.yaml" (builtins.toJSON {overrides = {};})}";

            # No setting stops the cleanup ticker (every 10 min), so filter its logs. The manifest
            # watcher's zero-manifests case became debug in 13.4.0 (#137058), needing no filter.
            log.filters = lib.concatStringsSep " " [
              "cleanup:warn"
            ];

            security = {
              secret_key = "$__file{${config.sops.secrets."grafana/secret-key".path}}";
              admin_password = "$__file{${config.sops.secrets."grafana/admin-password".path}}";
            };

            "auth.generic_oauth" = {
              enabled = true;
              name = "kanidm";
              icon = "signin";
              client_id = "grafana";
              client_secret = "$__file{${config.sops.secrets."grafana/oauth-client-secret".path}}";
              scopes = "openid profile email";
              auth_url = "https://${cfg.authDomain}/ui/oauth2";
              token_url = "https://${cfg.authDomain}/oauth2/token";
              api_url = "https://${cfg.authDomain}/oauth2/openid/grafana/userinfo";
              use_pkce = true;
              allow_sign_up = true;
              login_attribute_path = "preferred_username";

              # No grafana_role means Viewer; Admin comes only from the OIDC group, so revoking in kanidm revokes.
              role_attribute_path = "contains(grafana_role[*], 'Admin') && 'Admin' || 'Viewer'";
            };

            # Local login stays: kanidm sits behind the same edge, so OIDC-only locks you out when you
            # need to look. Defensible only because the admin password is real.
            auth.disable_login_form = false;
          };

          provision = {
            enable = true;

            datasources.settings.datasources = [
              {
                name = "Prometheus";
                uid = "prometheus";
                type = "prometheus";
                url = "http://127.0.0.1:${toString prom.port}";
                isDefault = true;
              }
              {
                name = "Loki";
                uid = "loki";
                type = "loki";
                url = "http://127.0.0.1:${toString loki.port}";
                # Loki's drilldown-limits route 401s "no org id" unless the tenant is sent. A tenant name, not
                # a secret: via $__file only because the module warns on inline secureJsonData.
                jsonData.httpHeaderName1 = "X-Scope-OrgID";
                secureJsonData.httpHeaderValue1 = lib.warnIf (config.services.loki.package.version != "3.7.11") ''
                  modules/den/aspects/services/grafana.nix: nixpkgs' loki is now ${config.services.loki.package.version}.
                  Check whether /loki/api/v1/drilldown-limits still 401s without X-Scope-OrgID; drop the header or bump this guard.
                '' "$__file{${pkgs.writeText "loki-tenant" "fake"}}";
              }
            ];

            dashboards.settings.providers = [
              {
                name = "fleet";
                # A directory: handed a file, grafana logs "error watching
                # folder" and the dashboard silently never appears.
                options.path = dashboardDir;
                # Read-only in the UI, since browser edits would be reverted on deploy.
                allowUiUpdates = false;
              }
            ];
          };
        };
      };
    };
  };
}
