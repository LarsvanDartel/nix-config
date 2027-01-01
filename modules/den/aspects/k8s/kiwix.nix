# k8s.kiwix — the judge languages' DevDocs, offline behind kanidm at devdocs.lvdar.nl, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;

  port = 8080;

  # docsDomain is hand-synced with services/_genix.nix, which bookmarks it in the contest Firefox.
  docsDomain = "devdocs.lvdar.nl";
in {
  den.aspects.k8s.kiwix = {
    includes = [den.aspects.services.k3s];

    # Ungated: kanidm SSO in front of the route is a full login.
    netbird-service = {host, ...}: {
      devdocs = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    kanidm-provision = {
      groups.kiwix-users = {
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
    in {
      cosmos.k8s = {
        images.kiwix = pkgs.dockerTools.streamLayeredImage {
          name = "kiwix";
          contents = [pkgs.kiwix-tools pkgs.cacert docsZims];
          # The image has no /tmp of its own.
          extraCommands = "mkdir -m 1777 tmp";
          config = {
            Entrypoint = [(lib.getExe' pkgs.kiwix-tools "kiwix-serve")];
            ExposedPorts."${toString port}/tcp" = {};
          };
        };

        secrets.kiwix.kiwix-oidc.data.client-secret.key = "kiwix/oauth-client-secret";

        isolation.kiwix.edge = [port];

        applications.kiwix = {
          templates.webApp.kiwix-docs = {
            image = config.cosmos.k8s.imageRefs.kiwix;
            inherit port;
            runAs = {
              uid = 940;
              gid = 940;
            };
            hostnames = [docsDomain];
          };

          resources = {
            deployments.kiwix-docs.spec.template.spec.containers.kiwix-docs.args =
              ["--address" "all" "--port" (toString port)]
              ++ map toString devdocs;

            # Static endpoints: nothing breaks when discovery is down. kanidm gates the group, not Envoy.
            securityPolicies.kiwix-docs.spec = {
              targetRefs = [
                {
                  group = "gateway.networking.k8s.io";
                  kind = "HTTPRoute";
                  name = "kiwix-docs";
                }
              ];
              oidc = {
                provider = {
                  issuer = "https://auth.lvdar.nl/oauth2/openid/kiwix";
                  authorizationEndpoint = "https://auth.lvdar.nl/ui/oauth2";
                  tokenEndpoint = "https://auth.lvdar.nl/oauth2/token";
                };
                clientID = "kiwix";
                clientSecret.name = "kiwix-oidc";
                redirectURL = "https://${docsDomain}/oauth2/callback";
                logoutPath = "/oauth2/logout";
              };
            };
          };
        };
      };
    };
  };
}
