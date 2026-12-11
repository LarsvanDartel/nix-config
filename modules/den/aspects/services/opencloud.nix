# services.opencloud — file sync and share, with Collabora editing over three WOPI domains (cloud, docs, wopi).
{lib, ...}: let
  defaultPorts = {
    cloud = 9200;
    wopi = 9300;
    docs = 9980;
  };

  # netbird-service publishes each defaultPorts key at its default `<key>.lvdar.nl`.
  domain = "cloud.lvdar.nl";
  docsDomain = "docs.lvdar.nl";
  # Collabora fetches documents here server-to-server, so it must resolve for Collabora too.
  wopiDomain = "wopi.lvdar.nl";

  url = "https://${domain}";
  auth = "https://auth.lvdar.nl";
  issuer = "${auth}/oauth2/openid/opencloud";
in {
  den.aspects.services.opencloud = {
    # Own OIDC; docs/wopi can't be gated (editor iframe and Collabora
    # server-to-server fetch).
    netbird-service = {host, ...}:
      lib.mapAttrs (_: port: {
        bearerAuth.enable = false;
        targets = [
          {
            peer = host.name;
            inherit port;
          }
        ];
      })
      defaultPorts;

    kanidm-provision = {
      groups = {
        opencloud-users = {
          overwriteMembers = false;
          members = ["lvdar"];
        };
        opencloud-admin.members = ["lvdar"];
      };
      oauth2.opencloud = {
        displayName = "Opencloud";
        public = true;
        originUrl = [
          "${url}/"
          "${url}/oidc-callback.html"
          "${url}/oidc-silent-redirect.html"
        ];
        originLanding = url;
        scopeMaps.opencloud-users = ["openid" "profile" "email" "opencloud_groups"];
        claimMaps.opencloud_groups = {
          joinType = "array";
          valuesByGroup = {
            opencloud-users = ["user"];
            opencloud-admin = ["admin"];
          };
        };
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      modulesPath,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.types) path port;

      cfg = config.cosmos.services.opencloud;
    in {
      options.cosmos.services.opencloud = {
        dataDir = mkOption {
          type = path;
          default = "/var/lib/opencloud";
          description = ''
            Everything OpenCloud owns: uploaded blobs, the search index, the user
            database. OC_BASE_DATA_PATH points here, so it is one directory
            rather than a split between state and data.
          '';
        };

        port = mkOption {
          type = port;
          default = defaultPorts.cloud;
        };
        wopiPort = mkOption {
          type = port;
          default = defaultPorts.wopi;
        };
        docsPort = mkOption {
          type = port;
          default = defaultPorts.docs;
        };
      };

      config = {
        cosmos.services.netbird.client.exposedPorts = [cfg.port cfg.wopiPort cfg.docsPort];

        # nixpkgs' tmpfiles rule fixes dataDir's mode on every boot.
        security.apparmor.includes."local/systemd-tmpfiles" = ''
          ${cfg.dataDir}/ rw,
        '';

        cosmos.system.impermanence.persist = {
          # JWT key, machine-auth key, service credentials: lose this and
          # everything under dataDir is orphaned.
          files = ["/etc/opencloud/opencloud.yaml"];
          # Tika's state is deliberately not persisted: DynamicUser fights the mount.
          directories = [
            {
              directory = "/var/lib/cool";
              user = "cool";
              group = "cool";
              mode = "0750";
            }
          ];
        };

        services.opencloud = {
          enable = true;
          # Rolling, as deployed: opencloud-production trails it, and OpenCloud
          # cannot downgrade an existing install.
          package = pkgs.opencloud;
          inherit url;
          inherit (cfg) port;
          stateDir = cfg.dataDir;

          address = "0.0.0.0";

          environment = {
            OC_INSECURE = "true";
            OC_LOG_LEVEL = "warn";
            PROXY_TLS = "false";
            PROXY_INSECURE_BACKENDS = "true";
            # The built-in `idp` would otherwise claim the OIDC routes.
            OC_EXCLUDE_RUN_SERVICES = "idp";
            OC_OIDC_ISSUER = issuer;
            # Set globally: OpenCloud defaults it to "web" in several places,
            # and any one falling back makes kanidm answer `invalid_client_id`.
            OC_OIDC_CLIENT_ID = "opencloud";

            SEARCH_EXTRACTOR_TYPE = "tika";
            SEARCH_EXTRACTOR_TIKA_TIKA_URL = "http://127.0.0.1:${toString config.services.tika.port}";

            # gaia's Stalwart mesh relay offers no auth or STARTTLS; hand-synced with gaia.nix relayClients.
            NOTIFICATIONS_SMTP_HOST = "gaia.nb.lvdar.nl";
            NOTIFICATIONS_SMTP_PORT = "2525";
            NOTIFICATIONS_SMTP_SENDER = "OpenCloud <cloud@lvdar.nl>";
            NOTIFICATIONS_SMTP_AUTHENTICATION = "none";
            NOTIFICATIONS_SMTP_ENCRYPTION = "none";

            OC_ADD_RUN_SERVICES = "collaboration";
            # Not loopback: Collabora reaches it back through the edge.
            COLLABORATION_HTTP_ADDR = "0.0.0.0:${toString cfg.wopiPort}";
          };

          settings = {
            proxy = {
              auto_provision_accounts = true;
              # A real claim would create groups that fight the role mapper.
              auto_provision_claims.groups = "not-a-real-claim";
              oidc.rewrite_well_known = true;
              role_assignment = {
                driver = "oidc";
                oidc_role_mapper = {
                  role_claim = "opencloud_groups";
                  role_mapping = [
                    {
                      role_name = "admin";
                      claim_value = "admin";
                    }
                    {
                      role_name = "user";
                      claim_value = "user";
                    }
                    {
                      role_name = "guest";
                      claim_value = "guest";
                    }
                  ];
                };
              };
              csp_config_file_location = "/etc/opencloud/csp.yaml";
            };

            # docs must frame and be framed by cloud, or the editor is blank.
            # Diff against opencloud-compose's csp.yaml on upgrade.
            csp.directives = {
              child-src = ["'self'"];
              connect-src = [
                "'self'"
                "blob:"
                "${auth}/"
                "https://raw.githubusercontent.com/opencloud-eu/awesome-apps/"
                # Map tiles are fetched over XHR, not only displayed.
                "https://tile.openstreetmap.org/"
              ];
              default-src = ["'none'"];
              font-src = ["'self'"];
              frame-ancestors = ["'self'" "https://${docsDomain}/"];
              frame-src = [
                "'self'"
                "blob:"
                "https://embed.diagrams.net/"
                "https://${docsDomain}/"
                # Silent token renewal runs in a hidden iframe.
                "${auth}/"
              ];
              img-src = [
                "'self'"
                "data:"
                "blob:"
                "https://${docsDomain}/"
                "https://tile.openstreetmap.org/"
                "https://raw.githubusercontent.com/opencloud-eu/awesome-apps/"
              ];
              manifest-src = ["'self'"];
              media-src = ["'self'"];

              # Without it Firefox falls back to default-src 'none' for worker chunks.
              worker-src = ["'self'" "blob:"];

              # NO form-action: it does not inherit default-src, and WOPI POSTs a form to Collabora;
              # restricting it to 'self' breaks the editor.
              object-src = ["'self'" "blob:"];
              script-src = ["'self'" "'unsafe-inline'" "${auth}/"];
              style-src = ["'self'" "'unsafe-inline'"];
            };

            graph.api = {
              graph_assign_default_user_role = false;
              graph_username_match = "none";
            };

            web.web.config.oidc = {
              metadata_url = "${issuer}/.well-known/openid-configuration";
              authority = auth;
              client_id = "opencloud";
              response_type = "code";
              scope = "openid profile email opencloud_groups";
            };

            collaboration = {
              app = {
                name = "Collabora";
                product = "Collabora";
                addr = "https://${docsDomain}";
                icon = "https://${docsDomain}/favicon.ico";
                insecure = false;
                licensecheckenable = false;

                # Collabora cannot find a proof key with a store config, and generating one puts a private
                # key in the store. Accepted: both ends are on this host behind an authenticating edge.
                proofkeys.disable = true;
              };
              wopi.wopisrc = "https://${wopiDomain}";
            };
          };
        };

        systemd.services.opencloud = {
          # Without network-online, `collaboration` cannot resolve docs.lvdar.nl at
          # boot and the unit fails and alerts before restarting (as services/ddns.nix).
          wants = ["network-online.target"];
          after = ["network-online.target" "nss-lookup.target"];

          # Go's route lookup needs AF_NETLINK; without it the collaboration startup
          # probe never passes and every document open fails.
          serviceConfig.RestrictAddressFamilies =
            lib.warnIf (lib.hasInfix "AF_NETLINK" (builtins.readFile (modulesPath + "/services/web-apps/opencloud.nix")))
            "services/opencloud.nix: nixpkgs' opencloud module now allows AF_NETLINK; drop the RestrictAddressFamilies addition"
            ["AF_NETLINK"];
        };

        # Seeded on the persistent side: the module's init unit races the /etc
        # bind mount under ProtectSystem=strict and fails with EROFS.
        systemd.services.opencloud-seed-config = {
          description = "Seed OpenCloud's machine config on the persistent volume";
          wantedBy = ["multi-user.target"];
          # After the bind mount: ordering before local-fs.target makes a cycle
          # that systemd breaks by dropping this job.
          after = ["persist-persist-etc-opencloud-opencloud.yaml.service"];
          before = [
            "opencloud-init-config.service"
            "opencloud.service"
          ];

          environment = {
            OC_BASE_DATA_PATH = cfg.dataDir;
            OC_URL = url;
          };

          path = [config.services.opencloud.package];

          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };

          script = let
            target = "/etc/opencloud/opencloud.yaml";
          in ''
            # Impermanence creates the file empty when its source is missing, and the module's init checks
            # only existence, leaving the server without a jwt_secret: test for content.
            if [ -s ${target} ]; then
              exit 0
            fi

            work="$(mktemp -d)"
            trap 'rm -rf "$work"' EXIT

            # Quietly: it prints the generated local admin password, which must not reach the journal.
            # That account is unused (logins come from kanidm); the value is in the config file.
            opencloud init --insecure true --config-path "$work" >/dev/null

            # Written into the existing file, not moved over it: the path is a bind mount, and replacing
            # it would leave the real copy on /persist untouched.
            cat "$work/opencloud.yaml" > ${target}
            chown ${config.services.opencloud.user}:${config.services.opencloud.group} ${target}
            chmod 0600 ${target}
          '';
        };

        # Loopback-only: a JVM that will parse anything it is handed.
        services.tika = {
          enable = true;
          listenAddress = "127.0.0.1";
        };

        # Rendered server-side; missing fonts are silently substituted. Collabora finds them
        # through fontconfig, which roles.server turns off.
        fonts.fontconfig.enable = true;
        fonts.packages = with pkgs; [
          atkinson-hyperlegible-next
          corefonts
          gentium
          libertinus
          newcomputermodern
          roboto
          source-sans
        ];

        services.collabora-online = {
          enable = true;
          port = cfg.docsPort;

          aliasGroups = [{host = "https://${wopiDomain}";}];

          settings = {
            server_name = docsDomain;
            user_interface.mode = "tabbed";

            storage.wopi = {
              "@allow" = true;
              alias_groups = {"@mode" = "groups";};
            };

            # Counterpart of OpenCloud's frame-ancestors above.
            net.content_security_policy = "frame-ancestors 'self' ${url}";

            # Without `termination`, coolwsd emits http:// URLs blocked as mixed content.
            ssl = {
              enable = false;
              termination = true;
            };
          };
        };

        systemd.services.coolwsd.serviceConfig = {
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          CapabilityBoundingSet = [
            "CAP_FOWNER"
            "CAP_CHOWN"
            "CAP_SYS_CHROOT"
            "CAP_SYS_ADMIN"
            "CAP_MKNOD"
          ];
        };
      };
    };
  };
}
