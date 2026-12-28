# k8s.kiwix — offline references behind kanidm: the judge languages' DevDocs at devdocs.lvdar.nl, Wikipedia at wiki.lvdar.nl, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;
  static = import ./_nixidy/static-volume.nix;

  port = 8080;

  # The owner of /tank/kiwix on the host; pinned and declared so NixOS never reallocates it.
  uid = 940;
  gid = 940;
  dataDir = "/tank/kiwix";

  # docsDomain is hand-synced with services/_genix.nix, which bookmarks it in the contest Firefox.
  docsDomain = "devdocs.lvdar.nl";
  wikiDomain = "wiki.lvdar.nl";

  # Kiwix book names (download.kiwix.org/zim/<name>.zim) served at wikiDomain, kept at their newest release.
  books = ["wikipedia_en_all_maxi"];

  runAs = {inherit uid gid;};

  # Static endpoints: nothing breaks when discovery is down. kanidm gates the group, not Envoy.
  oidc = route: client: domain: {
    targetRefs = [
      {
        group = "gateway.networking.k8s.io";
        kind = "HTTPRoute";
        name = route;
      }
    ];
    oidc = {
      provider = {
        issuer = "https://auth.lvdar.nl/oauth2/openid/${client}";
        authorizationEndpoint = "https://auth.lvdar.nl/ui/oauth2";
        tokenEndpoint = "https://auth.lvdar.nl/oauth2/token";
      };
      clientID = client;
      clientSecret.name = "${client}-oidc";
      redirectURL = "https://${domain}/oauth2/callback";
      logoutPath = "/oauth2/logout";
    };
  };
in {
  den.aspects.k8s.kiwix = {
    includes = [den.aspects.services.k3s];

    # Ungated: kanidm SSO in front of both routes is a full login.
    netbird-service = {host, ...}: {
      devdocs = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
      wiki = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    kanidm-provision = {
      groups.kiwix-users = {
        overwriteMembers = false;
        members = ["lvdar"];
      };
      # Wikipedia only; contest-users reach devdocs through kiwix-users but not this.
      groups.kiwix-wiki-users = {
        overwriteMembers = false;
        members = ["lvdar"];
      };

      oauth2.kiwix = {
        displayName = "Kiwix";
        basicSecret = "kiwix/oauth-client-secret";
        originUrl = ["https://${docsDomain}/oauth2/callback"];
        originLanding = "https://${docsDomain}";
        scopeMaps.kiwix-users = ["openid" "profile" "email"];
      };

      # A client of its own, so kanidm answers 403 to anyone outside kiwix-wiki-users (contest-users among them).
      oauth2.kiwix-wiki = {
        displayName = "Kiwix Wikipedia";
        basicSecret = "kiwix/wiki-oauth-client-secret";
        originUrl = ["https://${wikiDomain}/oauth2/callback"];
        originLanding = "https://${wikiDomain}";
        scopeMaps.kiwix-wiki-users = ["openid" "profile" "email"];
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      # The judge languages (k8s/domjudge.nix). Kiwix keeps only the last two releases
      # of each, so a cold build 404s once one here rotates out; bump with the .zim.sha256 next to it.
      devdocs = lib.mapAttrsToList (name: {
        release,
        hash,
      }:
        pkgs.fetchurl {
          url = "https://download.kiwix.org/zim/devdocs/devdocs_en_${name}_${release}.zim";
          inherit hash;
        }) {
        c = {
          release = "2026-10";
          hash = "sha256-W1wAzYPAy/x+iSIHIa+7wVzoIhDWIimsNjmhaaM1JDE=";
        };
        cpp = {
          release = "2026-10";
          hash = "sha256-7kheNVGzuPzXaQEm3f2NlqY7jIW3vYHGyzSomhoKAXk=";
        };
        openjdk = {
          release = "2026-08";
          hash = "sha256-SLBZEx/p+KqI3GZDksXMasWEQmLRQHsMMzkaKFycv48=";
        };
        kotlin = {
          release = "2026-10";
          hash = "sha256-QXEl9NcbnSX7fGFgA6Ez7D/vtJqX7fiaCjAox2/0c+U=";
        };
        python = {
          release = "2026-10";
          hash = "sha256-+axyu5nAsp9X3f8caG6Dtjs1Vo013Fi2O91+9VSoMAk=";
        };
        rust = {
          release = "2026-10";
          hash = "sha256-kDUPDPVbJhkLf9w7UvBvsmPYNdRFj3yHC+FaCmqFYCM=";
        };
        go = {
          release = "2026-10";
          hash = "sha256-zprD+htIDkcH5T7Ku4semHZL2AbK+41WK8Ff4OBazPg=";
        };
        javascript = {
          release = "2026-10";
          hash = "sha256-pKcM/9xo0scNQP9r1Vv0LHDS4YwkReW0gbIta5SV80Q=";
        };
        node = {
          release = "2026-08";
          hash = "sha256-MGC9A+5DaSCwO1TekI3jaKWONNnpZTTr2FvacSBoaSE=";
        };
      };

      # A directory of links: image contents are merged with lndir, which cannot take a lone file.
      docsZims = pkgs.linkFarm "kiwix-devdocs" (map (zim: {
          inherit (zim) name;
          path = zim;
        })
        devdocs);

      # Kiwix redirects <book>.zim to the newest release and publishes a metalink next to each one,
      # which aria2c downloads from several mirrors and checks.
      update = pkgs.writeShellApplication {
        name = "kiwix-wiki-update";
        runtimeInputs = [pkgs.aria2 pkgs.coreutils pkgs.curl pkgs.kiwix-tools];
        text = ''
          keep=()
          for book in "$@"; do
            url=$(curl -fsSIL -o /dev/null -w '%{url_effective}' "https://download.kiwix.org/zim/$book.zim")
            rel=''${url##*/zim/}
            if ! [[ $rel =~ ^[a-z_]+/''${book}_[0-9]{4}-[0-9]{2}\.zim$ ]]; then
              echo "$book: unexpected release path $url" >&2
              exit 1
            fi
            name=''${rel#*/}
            if [ ! -e "$name" ] || [ -e "$name.aria2" ]; then
              # aria2 ignores SSL_CERT_FILE and looks in a path the image does not have.
              aria2c --ca-certificate="$SSL_CERT_FILE" --follow-metalink=mem --continue=true --check-integrity=true --file-allocation=none \
                --auto-file-renaming=false --summary-interval=0 --console-log-level=warn \
                "https://download.kiwix.org/zim/$rel.meta4"
            fi
            keep+=("$name")
          done

          rm -f library.xml.new
          for name in "''${keep[@]}"; do
            kiwix-manage library.xml.new add "$PWD/$name"
          done
          mv library.xml.new library.xml

          for f in *.zim *.zim.aria2; do
            [ -e "$f" ] || continue
            for name in "''${keep[@]}"; do
              [ "$f" = "$name" ] && continue 2
            done
            rm -f "$f"
          done
        '';
      };

      # The images have no /tmp of their own.
      tmp = "mkdir -m 1777 tmp";
    in {
      users = {
        users.kiwix = {
          isSystemUser = true;
          inherit uid;
          group = "kiwix";
        };
        groups.kiwix.gid = gid;
      };

      # Not snapshotted or backed up: Kiwix is the source.
      systemd.tmpfiles.rules = ["d ${dataDir} 0755 ${toString uid} ${toString gid} - -"];

      cosmos.k8s = {
        images = {
          kiwix = pkgs.dockerTools.streamLayeredImage {
            name = "kiwix";
            contents = [pkgs.kiwix-tools pkgs.cacert docsZims];
            extraCommands = tmp;
            config = {
              Entrypoint = [(lib.getExe' pkgs.kiwix-tools "kiwix-serve")];
              ExposedPorts."${toString port}/tcp" = {};
            };
          };

          kiwix-update = pkgs.dockerTools.streamLayeredImage {
            name = "kiwix-update";
            contents = [update pkgs.cacert];
            extraCommands = tmp;
            config = {
              Entrypoint = [(lib.getExe update)];
              WorkingDir = dataDir;
              Env = ["SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"];
            };
          };
        };

        secrets.kiwix = {
          kiwix-oidc.data.client-secret = {
            key = "kiwix/oauth-client-secret";
          };
          kiwix-wiki-oidc.data.client-secret = {
            key = "kiwix/wiki-oauth-client-secret";
          };
        };

        isolation.kiwix = {
          edge = [port];
          internet = true;
        };

        applications.kiwix = {
          templates.webApp = {
            kiwix-docs = {
              image = config.cosmos.k8s.imageRefs.kiwix;
              inherit port runAs;
              hostnames = [docsDomain];
            };

            # Starts only on a library that exists; the update job writes the first one.
            kiwix-wiki = {
              image = config.cosmos.k8s.imageRefs.kiwix;
              inherit port runAs;
              hostnames = [wikiDomain];
              volumes.data = {
                path = dataDir;
                readOnly = true;
              };
            };
          };

          resources = {
            deployments.kiwix-docs.spec.template.spec.containers.kiwix-docs.args =
              ["--address" "all" "--port" (toString port)]
              ++ map toString devdocs;

            deployments.kiwix-wiki.spec.template.spec.containers.kiwix-wiki.args = [
              "--address"
              "all"
              "--port"
              (toString port)
              "--library"
              "${dataDir}/library.xml"
              "--monitorLibrary"
            ];

            securityPolicies.kiwix-docs.spec = oidc "kiwix-docs" "kiwix" docsDomain;
            securityPolicies.kiwix-wiki.spec = oidc "kiwix-wiki" "kiwix-wiki" wikiDomain;

            # Shares the wiki's claim: the library lists the books by their host paths, so it mounts there.
            cronJobs.kiwix-wiki-update.spec = {
              schedule = "0 3 1 * *";
              concurrencyPolicy = "Forbid";
              jobTemplate.spec.template.spec = {
                restartPolicy = "OnFailure";
                hostUsers = false;
                enableServiceLinks = false;
                securityContext = {
                  seccompProfile.type = "RuntimeDefault";
                  runAsUser = uid;
                  runAsGroup = gid;
                };
                containers.update = {
                  image = config.cosmos.k8s.imageRefs.kiwix-update;
                  args = books;
                  volumeMounts.${dataDir}.name = "data";
                };
                volumes.data.persistentVolumeClaim.claimName = static.claimName "kiwix-wiki" "data" dataDir;
              };
            };
          };
        };
      };
    };
  };
}
