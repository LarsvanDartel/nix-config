# k8s.domjudge — the DOMjudge contest judge: MariaDB, the domserver behind kanidm and four judgehosts, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;
  static = import ./_nixidy/static-volume.nix;
  inherit (import ./_domjudge/lib.nix) judgeCpus judgeKHz judgehostIds judgehostSibling otherCpus;

  domain = "judge.lvdar.nl";
  oauthPort = 4182;

  mariadbImage = "mariadb:11.4@sha256:250e1609e93c0e6aecf64bfbab2d84d5e89d2481540fe77447ff6c855c3b1873";
  # Pinned past the PHP2Shell fix (php8.3-fpm 8.3.6-0ubuntu0.24.04.13); older 9.0.1 builds are
  # vulnerable. Bump domserver and judgehost together.
  domserverDigest = "sha256:ae720873114e8abe09c1d81473c0ed4a287b74f1f9fceaa9be087baaeae309f4";
  domserverImage = "domjudge/domserver:9.0.1@${domserverDigest}";
  judgehostImage = "domjudge/judgehost:9.0.1@sha256:61c7361055fcb6b83cfaba276952ad9400dc12933d3b633595ef7edb5391e9c6";

  value = v: {value = v;};
  secret = key: {
    valueFrom.secretKeyRef = {
      name = "domjudge";
      inherit key;
    };
  };

  labels = name: {"app.kubernetes.io/name" = name;};

  dbPath = "/tank/domjudge/mariadb";
  db = static.mk "domjudge" "mariadb" dbPath;

  judgehostStart = builtins.readFile ./_domjudge/judgehost-start.sh;
  # A changed ConfigMap does not restart its pod on its own.
  checksum = text: builtins.hashString "sha256" text;
in {
  den.aspects.k8s.domjudge = {
    includes = [den.aspects.services.k3s];

    netbird-service = {host, ...}: {
      judge = {
        # Ungated: kanidm SSO is a full login, and /api/ falls back to the domserver's basic auth.
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    kanidm-provision = {
      groups.domjudge-users = {
        overwriteMembers = false;
        members = ["lvdar"];
      };

      oauth2.domjudge = {
        displayName = "DOMjudge";
        basicSecret = "domjudge/oauth-client-secret";
        originUrl = "https://${domain}/oauth2/callback";
        originLanding = "https://${domain}";
        scopeMaps.domjudge-users = ["openid" "profile" "email"];
        # preferred_username is the DOMjudge username: `lvdar`, not the SPN.
        preferShortUsername = true;
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      languages = import ./_domjudge/languages.nix {inherit lib pkgs;};
      importScript = import ./_domjudge/contests.nix {inherit lib pkgs;};

      # The path only names the PV; system.extraDependencies keeps the store path on the host.
      chroot = static.mk "domjudge" "chroot" (builtins.unsafeDiscardStringContext "${languages.chrootStore}");

      start = lib.genAttrs ["05-nix-secrets.sh" "20-remote-user.py" "80-nginx.sh"] (f: builtins.readFile (./_domjudge/start.ro + "/${f}"));
      images = config.cosmos.k8s.imageRefs;

      # One replica, recreated on change; hostUsers because the judgehosts run as host uids and MariaDB chowns its datadir.
      deployment = name: annotations: pod: {
        deployments.${name}.spec = {
          replicas = 1;
          strategy.type = "Recreate";
          selector.matchLabels = labels name;
          template = {
            metadata = {labels = labels name;} // lib.optionalAttrs (annotations != {}) {inherit annotations;};
            spec =
              {
                hostUsers = true;
                enableServiceLinks = false;
              }
              // pod;
          };
        };
      };

      hookJob = name: {
        jobs.${name} = {
          metadata.annotations = {
            "argocd.argoproj.io/hook" = "PostSync";
            "argocd.argoproj.io/hook-delete-policy" = "BeforeHookCreation";
          };
          spec.template.spec = {
            restartPolicy = "OnFailure";
            hostUsers = false;
            enableServiceLinks = false;
            securityContext.seccompProfile.type = "RuntimeDefault";
            containers.${name} = {
              image = images.domjudge-tools;
              command = ["/bin/${name}"];
              env = {
                CACHE_DIRECTORY = value "/cache";
                DJ_ADMIN_PASSWORD = secret "admin-password";
                MARIADB_ROOT_PASSWORD = secret "db-root-password";
              };
              volumeMounts."/cache".name = "cache";
            };
            volumes.cache.emptyDir = {};
          };
        };
      };

      judgehost = id: let
        name = "domjudge-judgehost-${toString id}";
      in
        deployment name {"checksum/start" = checksum judgehostStart;} {
          # The judgedaemon registers as <hostname>-<DAEMON_ID>.
          hostname = "judgehost";
          containers.judgehost = {
            image = judgehostImage;
            command = ["/scripts/judgehost-start.sh"];
            # Privileged with the host cgroup tree is upstream's judgehost setup; runguard unshares
            # the network namespace, so submissions cannot reach the domserver.
            securityContext = {
              privileged = true;
              runAsUser = 0;
            };
            env = {
              DOMSERVER_BASEURL = value "http://domjudge-domserver/";
              JUDGEDAEMON_USERNAME = value "judgehost";
              JUDGEDAEMON_PASSWORD = secret "judgehost-password";
              DAEMON_ID = value (toString id);
              # A host UID per container that nothing else gets (RLIMIT_NPROC counts per UID kernel-wide):
              # 60706-61183 is the block systemd leaves unused (UIDS-GIDS.md); DynamicUser takes 61184-65519.
              RUN_USER_UID_GID = value (toString (60800 + id));
            };
            volumeMounts = {
              "/sys/fs/cgroup".name = "cgroup";
              "/chroot/domjudge/nix" = {
                name = "chroot";
                readOnly = true;
              };
              "/scripts/judgehost-start.sh" = {
                name = "start";
                subPath = "judgehost-start.sh";
                readOnly = true;
              };
            };
          };
          volumes = {
            cgroup.hostPath = {
              path = "/sys/fs/cgroup";
              type = "Directory";
            };
            chroot.persistentVolumeClaim.claimName = chroot.claim;
            start.configMap = {
              name = "domjudge-judgehost-start";
              defaultMode = 493;
            };
          };
        };
    in {
      cosmos.k8s = {
        secrets.domjudge = {
          domjudge.data = {
            db-password = {
              key = "domjudge/db-password";
              generate = {
                rule = "hex";
                length = 24;
              };
            };
            db-root-password = {
              key = "domjudge/db-root-password";
              generate = {
                rule = "hex";
                length = 24;
              };
            };
            admin-password = {
              key = "domjudge/admin-password";
              generate = {
                rule = "hex";
                length = 16;
              };
            };
            judgehost-password = {
              key = "domjudge/judgehost-password";
              generate = {
                rule = "hex";
                length = 16;
              };
            };
          };
          domjudge-oidc.data = {
            client-secret = {
              key = "domjudge/oauth-client-secret";
            };
            cookie-secret = {
              key = "domjudge/cookie-secret";
              generate = {
                rule = "hex";
                length = 16;
              };
            };
          };
        };

        images.domjudge-tools = pkgs.dockerTools.streamLayeredImage {
          name = "domjudge-tools";
          contents = [languages.script importScript pkgs.cacert];
          # The image has no /tmp of its own.
          extraCommands = "mkdir -m 1777 tmp";
          config.Env = ["SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"];
        };

        isolation.domjudge = {
          edge = [4182];
          internet = true;
        };

        applications.domjudge.resources = lib.mkMerge (
          [
            db.resources
            chroot.resources

            {
              # The judgehosts are privileged and mount the host's cgroup tree.
              namespaces.domjudge.metadata.labels."pod-security.kubernetes.io/enforce" = "privileged";

              configMaps = {
                domjudge-start.data = start;
                domjudge-judgehost-start.data."judgehost-start.sh" = judgehostStart;
                # The image's php8.3-ds predates its PHP build (undefined fast_add_function) and fails every PHP start.
                domjudge-php.data."ds.ini" =
                  lib.warnIf (domserverDigest != "sha256:ae720873114e8abe09c1d81473c0ed4a287b74f1f9fceaa9be087baaeae309f4")
                  "domjudge: domserver image bumped; drop the ds.ini mask once its php8.3-ds loads again."
                  "";
              };

              services = {
                domjudge-db.spec = {
                  selector = labels "domjudge-db";
                  ports.mysql = {
                    port = 3306;
                    targetPort = 3306;
                  };
                };

                # The judgehosts and the jobs; port 80 stays cluster-internal.
                domjudge-domserver.spec = {
                  selector = labels "domjudge-domserver";
                  ports.http = {
                    port = 80;
                    targetPort = 80;
                  };
                };

                # The only routed Service: it reaches the domserver through oauth2-proxy.
                domjudge-web.spec = {
                  selector = labels "domjudge-domserver";
                  ports.http = {
                    port = oauthPort;
                    targetPort = oauthPort;
                  };
                };
              };

              httpRoutes.domjudge.spec = {
                parentRefs = [edge.parentRef];
                hostnames = [domain];
                rules = [
                  {
                    backendRefs = [
                      {
                        name = "domjudge-web";
                        port = oauthPort;
                      }
                    ];
                    # Slow problem-zip imports run for minutes.
                    timeouts.request = "600s";
                  }
                ];
              };

              # Every contest's first import downloads up to ~0.9 GB.
              jobs.domjudge-import.spec.activeDeadlineSeconds = 10800;
            }

            (deployment "domjudge-db" {} {
              containers.domjudge-db = {
                image = mariadbImage;
                # Upstream's compose flags; the packet size is for large testcases.
                args = ["--max-connections=1000" "--max-allowed-packet=512M"];
                ports.mysql.containerPort = 3306;
                env = {
                  MARIADB_DATABASE = value "domjudge";
                  MARIADB_USER = value "domjudge";
                  MARIADB_PASSWORD = secret "db-password";
                  MARIADB_ROOT_PASSWORD = secret "db-root-password";
                };
                # A bare TCP probe logs "Aborted connection ... unauthenticated" every period.
                readinessProbe.exec.command = ["/bin/sh" "-c" "MYSQL_PWD=\"$MARIADB_ROOT_PASSWORD\" exec mariadb-admin --user=root ping"];
                volumeMounts."/var/lib/mysql".name = "data";
              };
              volumes.data.persistentVolumeClaim.claimName = db.claim;
            })

            (deployment "domjudge-domserver" {"checksum/start" = checksum (builtins.toJSON start);} {
              containers = {
                domserver = {
                  image = domserverImage;
                  ports.http.containerPort = 80;
                  env = {
                    MYSQL_HOST = value "domjudge-db";
                    MYSQL_USER = value "domjudge";
                    MYSQL_DATABASE = value "domjudge";
                    MYSQL_PASSWORD = secret "db-password";
                    MYSQL_ROOT_PASSWORD = secret "db-root-password";
                    DJ_ADMIN_PASSWORD = secret "admin-password";
                    DJ_JUDGEHOST_PASSWORD = secret "judgehost-password";
                  };
                  readinessProbe.httpGet = {
                    path = "/api/v4/info";
                    port = 80;
                  };
                  volumeMounts = {
                    "/scripts/start.ro" = {
                      name = "start";
                      readOnly = true;
                    };
                    "/etc/php/8.3/mods-available/ds.ini" = {
                      name = "php";
                      subPath = "ds.ini";
                      readOnly = true;
                    };
                    "/opt/domjudge/domserver/webapp/var".name = "var";
                  };
                };

                # Trusts X-Forwarded-Preferred-Username (80-nginx.sh): this is the only routed way in,
                # and it replaces any client-sent value; --skip-auth-strip-headers covers /api/.
                oauth2-proxy = {
                  image = edge.oauth2ProxyImage;
                  args = [
                    "--provider=oidc"
                    "--oidc-issuer-url=https://auth.lvdar.nl/oauth2/openid/domjudge"
                    "--client-id=domjudge"
                    "--http-address=0.0.0.0:${toString oauthPort}"
                    "--upstream=http://127.0.0.1:80"
                    "--email-domain=*"
                    "--redirect-url=https://${domain}/oauth2/callback"
                    # kanidm persons without a mail address otherwise fail the callback with a 500.
                    "--oidc-email-claim=preferred_username"
                    "--code-challenge-method=S256"
                    "--skip-provider-button"
                    "--pass-user-headers=true"
                    "--set-xauthrequest=false"
                    # The API uses HTTP basic auth (submit CLI, judgehosts): the domserver answers 401 itself.
                    "--skip-auth-route=^/api/"
                    # --whitelist-domain is required: with an empty list, --reverse-proxy rejects every redirect.
                    "--reverse-proxy"
                    "--whitelist-domain=${domain}"
                    "--cookie-secure=true"
                  ];
                  ports.http.containerPort = oauthPort;
                  env = {
                    OAUTH2_PROXY_CLIENT_SECRET.valueFrom.secretKeyRef = {
                      name = "domjudge-oidc";
                      key = "client-secret";
                    };
                    OAUTH2_PROXY_COOKIE_SECRET.valueFrom.secretKeyRef = {
                      name = "domjudge-oidc";
                      key = "cookie-secret";
                    };
                  };
                  readinessProbe.httpGet = {
                    path = "/ping";
                    port = oauthPort;
                  };
                  securityContext = {
                    allowPrivilegeEscalation = false;
                    readOnlyRootFilesystem = true;
                    capabilities.drop = ["ALL"];
                  };
                };
              };
              volumes = {
                start.configMap = {
                  name = "domjudge-start";
                  defaultMode = 493;
                };
                php.configMap.name = "domjudge-php";
                # tmpfs: the setup script's setfacl fails on the overlay over ZFS without posixacl.
                var.emptyDir = {
                  medium = "Memory";
                  sizeLimit = "1Gi";
                };
              };
            })

            (hookJob "domjudge-languages")
            (hookJob "domjudge-import")
          ]
          ++ map judgehost judgehostIds
        );
      };

      # The toolchains are mounted from the store: keep them out of the garbage collector.
      system.extraDependencies = [languages.chrootStore];

      systemd = {
        # The mariadb entrypoint chowns its own datadir: tmpfiles must not.
        tmpfiles.rules = [
          "d /tank/domjudge 0700 root root -"
          "d ${dbPath} - - - -"
        ];

        # The judge cores do nothing else so judging speed matches the time limits: a busy sibling
        # slows a run 2.2x. Runs live in runguard's /domjudge cgroup, outside these slices.
        slices = lib.genAttrs ["system" "user" "machine"] (_: {
          sliceConfig.AllowedCPUs = otherCpus;
        });

        services = {
          # k3s reads the CPU topology at start, after the siblings went offline.
          domjudge-judge-cores = {
            description = "Reserve DOMjudge's judge cores at a fixed clock";
            wantedBy = ["multi-user.target"];
            before = ["k3s.service"];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };
            script =
              lib.concatMapStrings (id: ''
                echo 0 >/sys/devices/system/cpu/cpu${toString (judgehostSibling id)}/online
                f=/sys/devices/system/cpu/cpu${toString id}/cpufreq
                cat $f/cpuinfo_max_freq >$f/scaling_max_freq
                echo ${toString judgeKHz} >$f/scaling_min_freq
                echo ${toString judgeKHz} >$f/scaling_max_freq
              '')
              judgehostIds;
            preStop =
              lib.concatMapStrings (id: ''
                echo 1 >/sys/devices/system/cpu/cpu${toString (judgehostSibling id)}/online
                f=/sys/devices/system/cpu/cpu${toString id}/cpufreq
                cat $f/cpuinfo_min_freq >$f/scaling_min_freq
                cat $f/cpuinfo_max_freq >$f/scaling_max_freq
              '')
              judgehostIds;
          };

          k3s = {
            unitConfig.RequiresMountsFor = ["/tank/domjudge"];
            # A changed CPU-manager policy refuses to start on the old state.
            serviceConfig.ExecStartPre = "-${pkgs.coreutils}/bin/rm -f /var/lib/kubelet/cpu_manager_state";
          };
        };
      };

      # The kubelet keeps every other pod off the judge cores; the static policy alone leaves
      # the reserved CPUs in the shared pool.
      services.k3s.extraFlags = lib.mkAfter [
        "--kubelet-arg=cpu-manager-policy=static"
        "--kubelet-arg=cpu-manager-policy-options=strict-cpu-reservation=true"
        "--kubelet-arg=reserved-cpus=${judgeCpus}"
      ];

      # The pods' veths come and go with k3s: dhcpcd must not lease them.
      networking.dhcpcd.denyInterfaces = ["veth*"];
    };
  };
}
