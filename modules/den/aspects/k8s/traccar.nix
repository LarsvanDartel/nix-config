# k8s.traccar — GPS tracking (patched gt06 decoder, OIDC via kanidm) on Postgres, on endeavour's k3s.
{
  den,
  lib,
  ...
}: let
  edge = import ./_edge.nix;

  domain = "traccar.lvdar.nl";
  port = 8082;
  protocolPorts = {
    osmand = 5055;
    # Jimi IoT / Concox (JM-LL01 and other LL-series asset trackers).
    gt06 = 5023;
  };
  labels."app.kubernetes.io/name" = "traccar";
in {
  den.aspects.k8s.traccar = {
    includes = [den.aspects.services.k3s];

    netbird-service = {host, ...}:
      {
        traccar = {
          bearerAuth.enable = false;
          targets = edge.targets {inherit host;};
        };
      }
      # One L4 listener per decoder, reaching its NodePort on endeavour.
      // lib.mapAttrs' (name: port:
        lib.nameValuePair "traccar-${name}" {
          mode = "tcp";
          listenPort = port;
          bearerAuth.enable = false;
          targets = [
            {
              peer = host.name;
              inherit port;
            }
          ];
        })
      protocolPorts;

    kanidm-provision = {
      groups = {
        traccar-users = {
          overwriteMembers = false;
          members = ["lvdar"];
        };
        traccar-admin.members = ["lvdar"];
      };
      oauth2.traccar = {
        displayName = "Traccar";
        basicSecret = "traccar/oauth-client-secret";
        allowInsecureClientDisablePkce = true;
        originUrl = ["https://traccar.lvdar.nl/api/session/openid/callback" "org.traccar.manager://api/session/openid/callback"];
        originLanding = "https://traccar.lvdar.nl";
        scopeMaps.traccar-users = ["openid" "profile" "email" "traccar_groups"];
        claimMaps.traccar_groups = {
          joinType = "array";
          valuesByGroup = {
            traccar-users = ["traccar"];
            traccar-admin = ["traccar_admin"];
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
      # JDK 21 never offers post-quantum TLS; 25.0.5+ offers X25519MLKEM768 (JDK-8377391).
      traccar =
        lib.warnIf (lib.versionAtLeast pkgs.jdk_headless.version "25.0.5") ''
          modules/den/aspects/k8s/traccar.nix: nixpkgs' jdk_headless is now ${pkgs.jdk_headless.version},
          which offers post-quantum TLS; drop the jdk25_headless override.
        ''
        (pkgs.traccar.override {
          jdk_headless = pkgs.jdk25_headless;
          # jlink must be at least as new as the jmods it reads.
          jre_minimal = pkgs.jre_minimal.override {jdkOnBuild = pkgs.buildPackages.jdk25_headless;};
        });

      mapLeafs = lib.attrsets.mapAttrsRecursive (
        path: value: "<entry key='${lib.concatStringsSep "." path}'>${value}</entry>"
      );

      mkConfigEntry = config: lib.collect builtins.isString (mapLeafs config);

      mkConfig = configurationOptions:
        pkgs.writeText "traccar.xml" ''
          <?xml version='1.0' encoding='UTF-8'?>
          <!DOCTYPE properties SYSTEM 'http://java.sun.com/dtd/properties.dtd'>
          <properties>
              ${builtins.concatStringsSep "\n" (mkConfigEntry configurationOptions)}
          </properties>
        '';

      configFile = mkConfig settings;

      # Traccar stores its config as XML; secrets come from env (CONFIG_USE_ENVIRONMENT_VARIABLES).
      settings = {
        protocol = lib.mapAttrs (_: p: {port = toString p;}) protocolPorts;
        database = {
          driver = "org.postgresql.Driver";
          url = "jdbc:postgresql://traccar-db-rw:5432/traccar";
        };
        logger = {
          console = "true";
          level = "info";
        };
        web = {
          port = toString port;
          url = "https://${domain}";
          showUnknownDevices = "true";
        };
        # Without it a device's processing.copyAttributes (set in the UI) is silently ignored.
        processing.copyAttributes.enable = "true";
        notificator.types = "traccar,web,mail,command";
        # Rings Find Hub tags; each device needs `command.sender` and `command.findHub.url` attributes.
        command.findHub.enable = "true";
        # gaia's Stalwart mesh relay offers no auth or STARTTLS; hand-synced with gaia.nix relayClients.
        mail.smtp = {
          host = "gaia.nb.lvdar.nl";
          port = "2525";
          from = "traccar@lvdar.nl";
        };
        openid = {
          force = "true";
          clientId = "traccar";
          issuerUrl = "https://auth.lvdar.nl/oauth2/openid/traccar";
          groupsClaimName = "traccar_groups";
          allowGroup = "traccar";
          adminGroup = "traccar_admin";
          # Else a first OpenID login fails "Registration disabled". allowGroup still gates it; the
          # server-wide registration toggle would open anonymous sign-up.
          allowRegistration = "true";
        };
      };
    in {
      cosmos.k8s = {
        images.traccar = pkgs.dockerTools.streamLayeredImage {
          name = "traccar";
          contents = [pkgs.dockerTools.fakeNss];
          extraCommands = "mkdir -m 1777 tmp";
          config = {
            # Traccar resolves web/, templates/ and schema/ against its working directory.
            Entrypoint = [(lib.getExe traccar) "${configFile}"];
            WorkingDir = "${traccar}";
          };
        };

        secrets.traccar = {
          traccar.data = {
            OPENID_CLIENT_SECRET = {
              key = "traccar/oauth-client-secret";
            };
            NOTIFICATOR_TRACCAR_KEY.key = "traccar/notifications-key";
          };
        };

        isolation.traccar = {
          edge = [port];
          # Its command sender rings tags through the web UI there.
          to.find-hub = [4321];
          mesh.tcp = [5023 5055];
          postgres = true;
          mail = true;
          internet = true;
        };

        applications.traccar = {lib, ...}: {
          templates.webApp.traccar = {
            image = config.cosmos.k8s.imageRefs.traccar;
            inherit port;
            hostnames = [];
            runAs = {
              uid = 65534;
              gid = 65534;
            };
            envFrom = ["traccar"];
            postgres = {};
            env = {
              CONFIG_USE_ENVIRONMENT_VARIABLES = "true";
              # Traccar stores wall-clock times in the JVM zone; the H2 history was written in Europe/Amsterdam.
              TZ = "Europe/Amsterdam";
            };
          };

          resources = {
            deployments.traccar.spec.template.spec.containers.traccar = {
              env = {
                DATABASE_USER.valueFrom.secretKeyRef = {
                  name = "traccar-db-app";
                  key = "username";
                };
                DATABASE_PASSWORD.valueFrom.secretKeyRef = {
                  name = "traccar-db-app";
                  key = "password";
                };
              };
              ports = lib.mapAttrs (_: p: {containerPort = p;}) protocolPorts;
            };
            # Traccar creates ./override under its working directory, the read-only store path.
            deployments.traccar.spec.template.spec = {
              volumes.override.emptyDir = {};
              containers.traccar.volumeMounts.${builtins.unsafeDiscardStringContext "${traccar}/override"}.name = "override";
            };

            # /api/socket is a WebSocket held open; Envoy's 15 s default would cut it.
            httpRoutes.traccar.spec = {
              parentRefs = [edge.parentRef];
              hostnames = [domain];
              rules = [
                {
                  backendRefs = [
                    {
                      name = "traccar";
                      port = 80;
                    }
                  ];
                  timeouts.request = "0s";
                }
              ];
            };

            # The decoders' L4 targets on gaia; mesh-borne, so Local.
            services.traccar-decoders.spec = {
              type = "NodePort";
              externalTrafficPolicy = "Local";
              selector = labels;
              ports =
                lib.mapAttrs (_: p: {
                  port = p;
                  targetPort = p;
                  nodePort = p;
                  protocol = "TCP";
                })
                protocolPorts;
            };
          };
        };
      };
    };
  };
}
