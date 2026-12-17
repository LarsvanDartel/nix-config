# services.jellyfin — media server, configured declaratively through jellarr.
{inputs, ...}: let
  defaultPort = 8096;
in {
  # The tack patch adds the Authorization header: EnableLegacyAuthorization=false ignores X-Emby-Token alone (a silent 401).
  tack.inputs.jellarr = {
    url = "github:venkyr77/jellarr";
    patches = ["patches/jellarr/authorization-header.patch"];
    group = "services";
  };

  # Pins jellarr's pnpmDeps hash, which shifts with pnpm's store format; warns once upstream changes it.
  # To regenerate: set the replacement hash to "", build jellarr, copy "got:".
  nixpkgs.overlays = [
    (final: prev: {
      fetchPnpmDeps = args:
        prev.fetchPnpmDeps (
          if args.pname or null != "jellarr"
          then args
          else if args.hash == "sha256-jo1BjRAjjfNKF0xb5cLCuELSveHeJ98iLPhMDKP1QbI="
          then args // {hash = "sha256-7VXyltKa602y4vdmLYyLHFYbcwc8DKQ/dMzEKOYPHT0=";}
          else
            prev.lib.warn ''
              modules/den/aspects/services/jellyfin.nix: jellarr's pnpmDeps hash changed upstream; delete the fetchPnpmDeps override.
            ''
            args
        );
    })
  ];

  den.aspects.services.jellyfin.netbird-service = {host, ...}: {
    jellyfin = {
      bearerAuth.enable = false;
      targets = [
        {
          peer = host.name;
          port = defaultPort;
        }
      ];
    };
  };

  den.aspects.services.jellyfin.kanidm-provision = {
    groups = {
      jellyfin-users = {
        overwriteMembers = false;
        members = ["lvdar"];
      };
      jellyfin-movies = {
        overwriteMembers = false;
        members = ["lvdar"];
      };
      jellyfin-admin.members = ["lvdar"];
    };
    oauth2.jellyfin = {
      displayName = "Jellyfin";
      basicSecret = "keys/jellyfin/oauth-client-secret";
      originUrl = ["https://jellyfin.lvdar.nl/sso/OID/redirect/kanidm"];
      originLanding = "https://jellyfin.lvdar.nl";
      scopeMaps.jellyfin-users = ["openid" "profile" "email"];
      supplementaryScopeMaps.jellyfin-users = ["jellyfin_groups"];
      claimMaps.jellyfin_groups = {
        joinType = "array";
        valuesByGroup = {
          jellyfin-users = ["jellyfin"];
          jellyfin-admin = ["jellyfin_admin"];
          jellyfin-movies = ["jellyfin_movies"];
        };
      };
    };
  };

  den.aspects.services.jellyfin.nixos = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (lib.options) mkOption;
    inherit (lib.lists) optional;
    inherit (lib.types) bool path port;
    inherit (lib.modules) mkIf mkForce mkMerge;

    cfg = config.cosmos.services.jellyfin;
    proxy = config.cosmos.services.netbird.client.proxy;

    # Host pkgs, for the fetchPnpmDeps override above.
    jellarr = pkgs.callPackage "${inputs.jellarr}/nix/package.nix" {};

    xml = "${pkgs.xmlstarlet}/bin/xmlstarlet";
    # Jellyfin's AddDefaultCastReceivers migration defaults.
    castReceiverArgs = lib.concatMapStringsSep " " (r: "-s //CastReceiverApplications -t elem -n CastReceiverApplication --var app '$prev' -s '$app' -t elem -n Id -v ${r.id} -s '$app' -t elem -n Name -v ${r.name}") [
      {
        id = "F007D354";
        name = "Stable";
      }
      {
        id = "6F511C87";
        name = "Unstable";
      }
    ];
  in {
    imports = [inputs.jellarr.nixosModules.default];

    options.cosmos.services.jellyfin = {
      expose = mkOption {
        type = bool;
        default = false;
      };
      port = mkOption {
        type = port;
        default = defaultPort;
      };
      openFirewall = mkOption {
        type = bool;
        default = false;
      };

      vaapiDevice = mkOption {
        type = path;
        default = "/dev/dri/renderD128";
        description = ''
          The render node jellyfin transcodes on.

          Jellyfin keeps this in its own encoding.xml, so before jellarr drove
          it the value was whatever the setup wizard guessed — and it guessed a
          renderD12x number, which on a multi-GPU host names a card only by
          probe order. Set this to the `/dev/dri/by-path/pci-<addr>-render`
          symlink on such a host; see the same option on services.transcode.
        '';
      };
    };

    config = {
      cosmos.services.netbird.client.exposedPorts = [cfg.port];

      sops.secrets = {
        "keys/jellyfin/api-key" = {};
        "keys/jellyfin/lvdar-password".owner = "jellyfin";
      };

      sops.templates.jellarr-env = {
        content = ''
          JELLARR_API_KEY=${config.sops.placeholder."keys/jellyfin/api-key"}
        '';
        owner = "jellyfin";
      };

      cosmos.system.impermanence.persist.directories = [
        {
          directory = "/var/lib/jellyfin";
          user = "jellyfin";
          group = "jellyfin";
          mode = "0750";
        }
      ];

      services.jellyfin.enable = true;
      users.users.jellyfin.extraGroups = ["video" "render"];
      networking.firewall.allowedTCPPorts = optional cfg.openFirewall cfg.port;

      systemd.services.jellyfin.preStart = mkMerge [
        # jellarr has no network section. Without KnownProxies every visitor is netbird-proxy's address:
        # jellyfin counts all as LAN, and the crowdsec mesh whitelist drops every failed login.
        (mkIf (proxy.reporter != null) ''
          f=${config.services.jellyfin.configDir}/network.xml
          addr="$(cat ${proxy.addressFile} 2>/dev/null || true)"
          if [ -f "$f" ]; then
            ${xml} ed -L -d '//KnownProxies/*' "$f"
            if [ -n "$addr" ]; then
              ${xml} ed -L -s '//KnownProxies' -t elem -n string -v "$addr" "$f"
            fi
          fi
        '')
        # An empty CastReceiverApplications hides Google Cast in every client (jellyfin#11502); jellarr cannot set it.
        ''
          f=${config.services.jellyfin.configDir}/system.xml
          if [ -f "$f" ] && [ "$(${xml} sel -t -v 'count(//CastReceiverApplications/*)' "$f")" = 0 ]; then
            ${xml} ed -L ${castReceiverArgs} "$f"
          fi
        ''
      ];
      cosmos.services.netbird.client.proxy.restartUnits = ["jellyfin.service"];

      # Password logins reach jellyfin from the proxy, past nginx; jellyfin-bf bans brute force at the edge.
      services.crowdsec = mkIf config.services.crowdsec.enable {
        hub.collections = ["LePresidente/jellyfin"];
        settings.acquisitions = [
          {
            source = "journalctl";
            journalctl_filter = ["_SYSTEMD_UNIT=jellyfin.service"];
            labels.type = "syslog";
          }
        ];
      };

      services.jellarr = {
        enable = true;
        user = "jellyfin";
        group = "jellyfin";
        environmentFile = config.sops.templates.jellarr-env.path;

        bootstrap = {
          enable = true;
          apiKeyFile = config.sops.secrets."keys/jellyfin/api-key".path;
        };

        config = {
          version = 1;
          base_url = "http://localhost:${toString cfg.port}";

          encoding = {
            enableHardwareEncoding = true;
            hardwareAccelerationType = "vaapi";
            inherit (cfg) vaapiDevice;
            enableDecodingColorDepth10Hevc = true;
            allowHevcEncoding = true;
            allowAv1Encoding = true;
            hardwareDecodingCodecs = ["h264" "hevc" "mpeg2video" "vc1" "vp9" "av1"];
          };

          library.virtualFolders = [
            {
              name = "Movies";
              collectionType = "movies";
              libraryOptions.pathInfos = [{path = "/tank/media/library/movies";}];
            }
            {
              name = "Shows";
              collectionType = "tvshows";
              libraryOptions.pathInfos = [{path = "/tank/media/library/shows";}];
            }
            {
              # No online metadata to scrape.
              name = "Lectures";
              collectionType = "homevideos";
              libraryOptions.pathInfos = [{path = "/tank/media/library/lectures";}];
            }
            {
              name = "Anime";
              collectionType = "tvshows";
              libraryOptions.pathInfos = [{path = "/tank/media/library/anime";}];
            }
          ];

          users = [
            {
              name = "lvdar@lvdar.nl";
              passwordFile = config.sops.secrets."keys/jellyfin/lvdar-password".path;
              policy.isAdministrator = true;
            }
          ];

          branding = {
            loginDisclaimer = ''
              <form action="https://jellyfin.lvdar.nl/sso/OID/start/kanidm">
                <button class="raised block emby-button button-submit">
                  Sign in with SSO
                </button>
              </form>
            '';
            customCss = ''
              a.raised.emby-button {
                padding: 0.9em 1em;
                color: inherit !important;
              }

              .disclaimerContainer {
                display: block;
              }
            '';
          };

          system = {
            trickplayOptions = {
              enableHwAcceleration = true;
              enableHwEncoding = true;
            };
            pluginRepositories = [
              {
                name = "Jellyfin Stable";
                url = "https://repo.jellyfin.org/files/plugin/manifest.json";
                enabled = true;
              }
              {
                name = "Jellyfin SSO Plugin";
                url = "https://raw.githubusercontent.com/9p4/jellyfin-plugin-sso/manifest-release/manifest.json";
                enabled = true;
              }
              {
                name = "Intro Skipper";
                url = "https://intro-skipper.org/manifest.json";
                enabled = true;
              }
            ];
          };
        };
      };

      # jellarr's module has no package option.
      systemd.services.jellarr.serviceConfig.ExecStart = mkForce (lib.getExe jellarr);

      services.nginx.virtualHosts = mkIf (cfg.expose && !config.cosmos.networking.edgeTerminated) {
        "jellyfin.lvdar.nl" = {
          forceSSL = true;
          enableACME = false;
          sslCertificate = "/var/lib/acme/lvdar.nl/fullchain.pem";
          sslCertificateKey = "/var/lib/acme/lvdar.nl/key.pem";
          locations."/".proxyPass = "http://127.0.0.1:${toString cfg.port}";
        };
      };
    };
  };
}
