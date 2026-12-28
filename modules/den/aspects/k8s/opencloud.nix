# k8s.opencloud — file sync and share with Collabora editing over three WOPI domains (cloud, docs, wopi) and Tika search, login through kanidm, on endeavour's k3s.
{
  den,
  lib,
  ...
}: let
  stage = "live";
  live = stage == "live";

  edge = import ./_edge.nix;
  domainOf = name:
    if live
    then "${name}.lvdar.nl"
    else edge.testDomain name;
  domain = domainOf "cloud";
  docsDomain = domainOf "docs";
  # Collabora fetches documents here server-to-server, so it must resolve for Collabora too.
  wopiDomain = domainOf "wopi";

  url = "https://${domain}";
  auth = "https://auth.lvdar.nl";
  issuer = "${auth}/oauth2/openid/opencloud";

  # The owner of the data on the host; pinned once the NixOS module is gone.
  uid = 978;
  gid = 979;

  ports = {
    cloud = 9200;
    wopi = 9300;
    docs = 9980;
    tika = 9998;
  };

  collabora = "collabora/code:26.04.6.2.1";
  # Config files the NixOS module renders from `services.opencloud.settings`, one per service.
  configFiles = {
    "proxy.yaml" = {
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
    "csp.yaml".directives = {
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

    "graph.yaml".api = {
      graph_assign_default_user_role = false;
      graph_username_match = "none";
    };

    "web.yaml".web.config.oidc = {
      metadata_url = "${issuer}/.well-known/openid-configuration";
      authority = auth;
      client_id = "opencloud";
      response_type = "code";
      scope = "openid profile email opencloud_groups";
    };

    "collaboration.yaml" = {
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
  configData = lib.mapAttrs (_: builtins.toJSON) configFiles;

  # Ungated like the host: the editor iframe and Collabora's server-to-server fetch can't follow a gate.
  openService = name: {host, ...}: {
    ${
      if live
      then name
      else "${name}-k8s"
    } = {
      domain = domainOf name;
      bearerAuth.enable = false;
      targets = edge.targets {inherit host;};
    };
  };

  labelsOf = name: {"app.kubernetes.io/name" = name;};
  route = name: hostname: {
    parentRefs = [edge.parentRef];
    hostnames = [hostname];
    rules = [
      {
        backendRefs = [
          {
            inherit name;
            port = 80;
          }
        ];
      }
    ];
  };
  service = name: port: servicePort: {
    selector = labelsOf name;
    ports.http = {
      port = servicePort;
      targetPort = port;
    };
  };
in {
  den.aspects.k8s.opencloud = {
    includes = [den.aspects.services.k3s];

    # Own OIDC; docs/wopi can't be gated (editor iframe and Collabora server-to-server fetch).
    netbird-service = {host, ...}:
      openService "cloud" {inherit host;}
      // openService "docs" {inherit host;}
      // openService "wopi" {inherit host;};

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

    nixos = {lib, ...}: {
      users = lib.mkIf live {
        users.opencloud = {
          isSystemUser = true;
          inherit uid;
          group = "opencloud";
        };
        groups.opencloud.gid = gid;
      };

      # No Secret: opencloud.yaml on the config volume carries every key.
      cosmos.k8s.isolation.opencloud = {
        edge = [9200 9300 9980];
        gaia = true;
        mail = true;
      };

      cosmos.k8s.applications.opencloud = {
        templates.webApp.opencloud = {
          # Rolling, as deployed: opencloud-production trails it, and OpenCloud cannot downgrade an install.
          image = "opencloudeu/opencloud-rolling:9.2.0";
          port = ports.cloud;
          hostnames = [domain];
          runAs = {inherit uid gid;};
          volumes = {
            # Everything OpenCloud owns: blobs, the search index, the user database.
            data = {
              path =
                if live
                then "/tank/opencloud"
                else "/tank/k8s-test/opencloud/data";
              mountPath = "/var/lib/opencloud";
            };
            # opencloud.yaml holds the JWT and service keys: lose it and everything under data is orphaned.
            config = {
              path =
                if live
                then "/persist/etc/opencloud"
                else "/tank/k8s-test/opencloud/config";
              mountPath = "/etc/opencloud";
            };
          };
          env = {
            OC_URL = url;
            OC_BASE_DATA_PATH = "/var/lib/opencloud";
            OC_CONFIG_DIR = "/etc/opencloud";
            PROXY_HTTP_ADDR = "0.0.0.0:${toString ports.cloud}";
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
            SEARCH_EXTRACTOR_TIKA_TIKA_URL = "http://tika.opencloud.svc:${toString ports.tika}";

            # gaia's Stalwart mesh relay offers no auth or STARTTLS; hand-synced with gaia.nix relayClients.
            NOTIFICATIONS_SMTP_HOST = "gaia.nb.lvdar.nl";
            NOTIFICATIONS_SMTP_PORT = "2525";
            NOTIFICATIONS_SMTP_SENDER = "OpenCloud <cloud@lvdar.nl>";
            NOTIFICATIONS_SMTP_AUTHENTICATION = "none";
            NOTIFICATIONS_SMTP_ENCRYPTION = "none";

            OC_ADD_RUN_SERVICES = "collaboration";
            # Not loopback: Collabora reaches it back through the edge.
            COLLABORATION_HTTP_ADDR = "0.0.0.0:${toString ports.wopi}";
          };
        };

        resources = {
          namespaces.opencloud.metadata.labels."pod-security.kubernetes.io/enforce" = "privileged";

          configMaps.opencloud-config.data = configData;

          deployments.opencloud.spec.template = {
            # A changed config file does not restart the pod on its own.
            metadata.annotations."checksum/config" = builtins.hashString "sha256" (builtins.toJSON configData);
            spec = {
              containers.opencloud = {
                ports.wopi.containerPort = ports.wopi;
                volumeMounts =
                  lib.mapAttrs' (file: _:
                    lib.nameValuePair "/etc/opencloud/${file}" {
                      name = "settings";
                      subPath = file;
                      readOnly = true;
                    })
                  configData;
              };
              volumes.settings.configMap.name = "opencloud-config";
            };
          };

          services.opencloud-wopi.spec = service "opencloud" ports.wopi 80;
          httpRoutes.opencloud-wopi.spec = route "opencloud-wopi" wopiDomain;

          # Rendered server-side; fonts beyond the image's are substituted.
          deployments.collabora.spec = {
            replicas = 1;
            strategy.type = "Recreate";
            selector.matchLabels = labelsOf "collabora";
            template = {
              metadata.labels = labelsOf "collabora";
              spec = {
                hostUsers = true;
                enableServiceLinks = false;
                containers.collabora = {
                  image = collabora;
                  ports.http.containerPort = ports.docs;
                  env = {
                    aliasgroup1.value = "https://${wopiDomain}";
                    DONT_GEN_SSL_CERT.value = "YES";
                    # Without ssl.termination, coolwsd emits http:// URLs blocked as mixed content;
                    # frame_ancestors is the counterpart of OpenCloud's frame-ancestors.
                    extra_params.value = lib.concatStringsSep " " [
                      "--o:ssl.enable=false"
                      "--o:ssl.termination=true"
                      "--o:server_name=${docsDomain}"
                      "--o:user_interface.mode=tabbed"
                      "--o:net.frame_ancestors=${domain}"
                    ];
                  };
                  # The caps the NixOS unit bounds coolwsd to; unconfined seccomp and AppArmor as in
                  # opencloud-compose, because Collabora mounts and chroots its per-document jails.
                  securityContext = {
                    capabilities = {
                      drop = ["ALL"];
                      add = ["FOWNER" "CHOWN" "SYS_CHROOT" "SYS_ADMIN" "MKNOD"];
                    };
                    seccompProfile.type = "Unconfined";
                    appArmorProfile.type = "Unconfined";
                  };
                };
              };
            };
          };
          services.collabora.spec = service "collabora" ports.docs 80;
          httpRoutes.collabora.spec = route "collabora" docsDomain;

          # An unauthenticated parser, reachable only from this namespace's pods and never routed.
          deployments.tika.spec = {
            replicas = 1;
            strategy.type = "Recreate";
            selector.matchLabels = labelsOf "tika";
            template = {
              metadata.labels = labelsOf "tika";
              spec = {
                hostUsers = false;
                enableServiceLinks = false;
                securityContext.seccompProfile.type = "RuntimeDefault";
                containers.tika = {
                  image = "apache/tika:3.4.0.0";
                  ports.http.containerPort = ports.tika;
                };
              };
            };
          };
          services.tika.spec = service "tika" ports.tika ports.tika;
        };
      };
    };
  };
}
