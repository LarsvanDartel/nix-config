# k8s.configarr — hourly Configarr and aldoborrero/configarr runs that hold the *arr, Prowlarr, Seerr and Bazarr settings, on endeavour's k3s.
{den, ...}: {
  den.aspects.k8s.configarr = {
    includes = [den.aspects.services.k3s];

    nixos = {
      config,
      lib,
      ...
    }: let
      ref = key: config.cosmos.k8s.sopsRef {inherit key;};

      # Reports without changing anything while true.
      dryRun = false;

      configarr = let
        blockIds = ["lvdar-block-no-release-group" "lvdar-block-executable-lure" "lvdar-block-not-english-original"];
        scores = score: names: map (name: {inherit name score;}) names;
        # Trial without usenet: also off in lidarr's delay profile below and in _soularr/rescue.py.
        torrentOnly = {
          enableUsenet = false;
          enableTorrent = true;
          preferredProtocol = "torrent";
          usenetDelay = 120;
          torrentDelay = 0;
          bypassIfHighestQuality = false;
          bypassIfAboveCustomFormatScore = false;
          minimumCustomFormatScore = 0;
        };
        failDownloads = names: {
          data =
            map (n: {
              name = "${n} (Prowlarr)";
              fail_downloads = ["Executables" "Potentially Dangerous"];
            })
            names;
        };
        clients = cat: prio: {
          data = [
            {
              name = "SABnzbd";
              type = "sabnzbd";
              enable = true;
              priority = 1;
              remove_completed_downloads = true;
              remove_failed_downloads = true;
              fields =
                {
                  host = "sabnzbd.downloads.svc";
                  port = 80;
                  api_key = ref "sabnzbd/api-key";
                }
                // cat
                // prio;
            }
            {
              name = "Transmission";
              type = "transmission";
              enable = true;
              priority = 1;
              remove_completed_downloads = true;
              remove_failed_downloads = true;
              fields =
                {
                  host = "transmission.downloads.svc";
                  port = 9091;
                  url_base = "/transmission/";
                }
                // cat;
            }
          ];
          update_password = false;
          delete_unmanaged.enabled = true;
        };
      in {
        telemetry = false;

        customFormatDefinitions = [
          {
            trash_id = "lvdar-block-no-release-group";
            trash_scores.default = -10000;
            name = "Block: no release group";
            includeCustomFormatWhenRenaming = false;
            specifications = [
              {
                name = "No Release Group";
                implementation = "ReleaseGroupSpecification";
                negate = true;
                required = true;
                fields.value = ".";
              }
            ];
          }
          {
            trash_id = "lvdar-block-executable-lure";
            trash_scores.default = -10000;
            name = "Block: executable lure";
            includeCustomFormatWhenRenaming = false;
            specifications = [
              {
                name = "Executable extension";
                implementation = "ReleaseTitleSpecification";
                negate = false;
                required = true;
                fields.value = "(?i)\\.(exe|lnk|scr|bat|cmd|msi|pif)\\b";
              }
            ];
          }
          {
            trash_id = "lvdar-block-not-english-original";
            trash_scores.default = -10000;
            name = "Block: not English/Original";
            includeCustomFormatWhenRenaming = false;
            specifications = [
              {
                name = "Not English";
                implementation = "LanguageSpecification";
                negate = true;
                required = true;
                fields.value = 1;
              }
              {
                name = "Not Original";
                implementation = "LanguageSpecification";
                negate = true;
                required = true;
                fields.value = -2;
              }
            ];
          }
        ];

        sonarr.series = {
          base_url = "http://sonarr.sonarr.svc";
          api_key = ref "sonarr/api-key";
          quality_definition.type = "series";
          include = [
            # WEB-1080p
            {
              template = "72dae194fc92bf828f32cde7744e51a1";
              source = "TRASH";
              rename = "HD-1080p";
            }
            # [Anime] Remux-1080p
            {
              template = "20e0fc959f1f1704bed501f23bdae76f";
              source = "TRASH";
              rename = "Anime";
            }
          ];
          # Upgrades stay off: no re-downloads of the existing library.
          quality_profiles = [
            {
              name = "HD-1080p";
              upgrade.allowed = false;
            }
            {
              name = "Anime";
              upgrade.allowed = false;
              quality_definition.type = "anime";
            }
          ];
          custom_formats = [
            {
              trash_ids = blockIds;
              assign_scores_to = scores (-10000) ["HD-1080p" "Anime" "Any"];
            }
            # AV1: services.transcode re-encodes the library to AV1.
            {
              trash_ids = ["15a05bc7c1a36e2b57fd628f8977e2fc"];
              assign_scores_to = scores 0 ["HD-1080p" "Anime"];
            }
          ];
          delete_unmanaged_custom_formats.enabled = true;
          delete_unmanaged_quality_profiles = {
            enabled = true;
            ignore = ["Any"];
          };
          root_folders = ["/tank/media/library/shows" "/tank/media/library/anime"];
          delay_profiles.default = torrentOnly;
          download_clients = clients {tv_category = "sonarr";} {
            recent_tv_priority = -100;
            older_tv_priority = -100;
          };
          indexer_settings = failDownloads ["1337x" "EZTV" "Knaben" "Nyaa.si" "NZBgeek" "The Pirate Bay"];
          media_naming_api = {
            renameEpisodes = true;
            replaceIllegalCharacters = true;
            colonReplacementFormat = 3;
            multiEpisodeStyle = 5;
            standardEpisodeFormat = "{Series CleanTitle} - S{season:00}E{episode:00} - {Episode Title} {Quality Full} {MediaInfo Simple}";
            dailyEpisodeFormat = "{Series CleanTitle} - {Air-Date} - {Episode Title} {Quality Full} {MediaInfo Simple}";
            animeEpisodeFormat = "{Series CleanTitle} - S{season:00}E{episode:00} - {Episode Title} {Quality Full} {MediaInfo Simple}";
            seriesFolderFormat = "{Series TitleYear}";
            seasonFolderFormat = "Season {season:00}";
            specialsFolderFormat = "Specials";
          };
          media_management = {
            autoUnmonitorPreviouslyDownloadedEpisodes = true;
            recycleBin = "";
            recycleBinCleanupDays = 7;
            downloadPropersAndRepacks = "preferAndUpgrade";
            createEmptySeriesFolders = false;
            deleteEmptyFolders = false;
            fileDate = "none";
            rescanAfterRefresh = "always";
            setPermissionsLinux = true;
            chmodFolder = "775";
            chownGroup = "";
            episodeTitleRequired = "always";
            skipFreeSpaceCheckWhenGrabbing = false;
            skipFreeSpaceCheckWhenImporting = false;
            minimumFreeSpaceWhenImporting = 100;
            copyUsingHardlinks = true;
            useScriptImport = false;
            scriptImportPath = "";
            importExtraFiles = true;
            extraFileExtensions = "srt";
            enableMediaInfo = true;
            userRejectedExtensions = "";
            seasonPackUpgrade = "all";
            seasonPackUpgradeThreshold = 100;
          };
        };

        radarr.movies = {
          base_url = "http://radarr.radarr.svc";
          api_key = ref "radarr/api-key";
          quality_definition.type = "movie";
          # HD Bluray + WEB
          include = [
            {
              template = "d1d67249d3890e49bc12e275d989a7e9";
              source = "TRASH";
              rename = "HD-1080p";
            }
          ];
          quality_profiles = [
            {
              name = "HD-1080p";
              upgrade.allowed = false;
            }
          ];
          custom_formats = [
            {
              trash_ids = blockIds;
              assign_scores_to = scores (-10000) ["HD-1080p" "Any"];
            }
            # AV1
            {
              trash_ids = ["cae4ca30163749b891686f95532519bd"];
              assign_scores_to = scores 0 ["HD-1080p"];
            }
          ];
          delete_unmanaged_custom_formats.enabled = true;
          delete_unmanaged_quality_profiles = {
            enabled = true;
            ignore = ["Any"];
          };
          root_folders = ["/tank/media/library/movies"];
          delay_profiles.default = torrentOnly;
          download_clients = clients {movie_category = "radarr";} {
            recent_movie_priority = -100;
            older_movie_priority = -100;
          };
          indexer_settings = failDownloads ["1337x" "Knaben" "Nyaa.si" "NZBgeek" "The Pirate Bay"];
          media_naming_api = {
            renameMovies = true;
            replaceIllegalCharacters = true;
            colonReplacementFormat = "spaceDashSpace";
            standardMovieFormat = "{Movie CleanTitle} ({Release Year}) {Quality Title} {MediaInfo Simple}";
            movieFolderFormat = "{Movie Title} ({Release Year})";
          };
          media_management = {
            autoUnmonitorPreviouslyDownloadedMovies = true;
            recycleBin = "";
            recycleBinCleanupDays = 7;
            downloadPropersAndRepacks = "preferAndUpgrade";
            createEmptyMovieFolders = false;
            deleteEmptyFolders = false;
            fileDate = "none";
            rescanAfterRefresh = "always";
            autoRenameFolders = false;
            pathsDefaultStatic = false;
            setPermissionsLinux = true;
            chmodFolder = "775";
            chownGroup = "";
            skipFreeSpaceCheckWhenImporting = false;
            minimumFreeSpaceWhenImporting = 100;
            copyUsingHardlinks = true;
            useScriptImport = false;
            scriptImportPath = "";
            importExtraFiles = true;
            extraFileExtensions = "srt";
            enableMediaInfo = true;
          };
        };

        # Root folders and metadata profiles stay unmanaged: a Lidarr root folder references those profiles.
        lidarr.music = {
          base_url = "http://lidarr.lidarr.svc";
          api_key = ref "lidarr/api-key";
          quality_profiles = [
            {
              name = "FLAC or 320";
              upgrade = {
                allowed = true;
                until_quality = "Lossless";
                until_score = 0;
              };
              min_format_score = 0;
              quality_sort = "top";
              qualities = [
                {
                  name = "Lossless";
                  qualities = ["FLAC" "FLAC 24bit"];
                }
                {name = "MP3-320";}
              ];
            }
          ];
          delete_unmanaged_quality_profiles = {
            enabled = true;
            ignore = ["Any"];
          };
          delay_profiles.default = {
            items = [
              {
                name = "Usenet";
                protocol = "UsenetDownloadProtocol";
                allowed = false;
                delay = 0;
              }
              {
                name = "Torrent";
                protocol = "TorrentDownloadProtocol";
                allowed = true;
                delay = 0;
              }
            ];
            bypassIfHighestQuality = true;
            bypassIfAboveCustomFormatScore = false;
            minimumCustomFormatScore = 0;
          };
          download_clients = clients {music_category = "lidarr";} {
            recent_music_priority = -100;
            older_music_priority = -100;
          };
          media_naming_api = {
            renameTracks = true;
            replaceIllegalCharacters = true;
            colonReplacementFormat = 4;
            standardTrackFormat = "{Album Title} ({Release Year})/{Artist Name} - {Album Title} - {track:00} - {Track Title}";
            multiDiscTrackFormat = "{Album Title} ({Release Year})/{Medium Format} {medium:00}/{Artist Name} - {Album Title} - {track:00} - {Track Title}";
            artistFolderFormat = "{Artist Name}";
          };
          media_management = {
            autoUnmonitorPreviouslyDownloadedTracks = false;
            recycleBin = "";
            recycleBinCleanupDays = 7;
            downloadPropersAndRepacks = "preferAndUpgrade";
            createEmptyArtistFolders = false;
            deleteEmptyFolders = false;
            fileDate = "none";
            watchLibraryForChanges = true;
            rescanAfterRefresh = "always";
            allowFingerprinting = "newFiles";
            setPermissionsLinux = false;
            chmodFolder = "755";
            chownGroup = "";
            skipFreeSpaceCheckWhenImporting = false;
            minimumFreeSpaceWhenImporting = 100;
            copyUsingHardlinks = true;
            enableMediaInfo = true;
            useScriptImport = false;
            scriptImportPath = "";
            importExtraFiles = true;
            extraFileExtensions = "lrc,elrc,txt";
          };
        };

        prowlarr.main = let
          public = "Search only (public)";
          prowlarrUrl = "http://prowlarr.prowlarr.svc";
          keep = {delete_unmanaged.enabled = true;};
        in {
          base_url = prowlarrUrl;
          api_key = ref "prowlarr/api-key";
          tags = ["flaresolverr"];
          delete_unmanaged_tags.enabled = true;
          sync_profiles =
            keep
            // {
              data = [
                {
                  name = "Standard";
                  enable_rss = true;
                  enable_automatic_search = true;
                  enable_interactive_search = true;
                  minimum_seeders = 5;
                }
                {
                  name = public;
                  enable_rss = false;
                  enable_automatic_search = true;
                  enable_interactive_search = true;
                  minimum_seeders = 5;
                }
              ];
            };
          indexer_proxies =
            keep
            // {
              data = [
                {
                  name = "FlareSolverr";
                  type = "FlareSolverr";
                  tags = ["flaresolverr"];
                  fields = {
                    host = "http://flaresolverr.flaresolverr.svc.cluster.local:80/";
                    requestTimeout = 60;
                  };
                }
              ];
            };
          indexers =
            keep
            // {
              data = [
                {
                  name = "1337x";
                  definition = "1337x";
                  enable = true;
                  priority = 30;
                  sync_profile = public;
                  tags = ["flaresolverr"];
                  fields = {
                    primarydownloadlink = 1;
                    fallbackdownloadlink = 0;
                    disablesort = false;
                    sort = 2;
                    type = 1;
                  };
                }
                {
                  name = "EZTV";
                  definition = "eztv";
                  enable = true;
                  priority = 30;
                  sync_profile = public;
                  tags = ["flaresolverr"];
                }
                {
                  name = "Knaben";
                  definition = "Knaben";
                  enable = true;
                  priority = 10;
                  sync_profile = "Standard";
                  fields.baseUrl = "https://knaben.org/";
                }
                {
                  name = "Nyaa.si";
                  definition = "nyaasi";
                  enable = true;
                  priority = 15;
                  sync_profile = "Standard";
                  fields = {
                    prefer_magnet_links = true;
                    sonarr_compatibility = false;
                    strip_s01 = false;
                    radarr_compatibility = false;
                    "filter-id" = 0;
                    "cat-id" = 0;
                    sort = 0;
                    type = 1;
                  };
                }
                {
                  name = "NZBgeek";
                  definition = "Newznab";
                  enable = true;
                  priority = 25;
                  sync_profile = "Standard";
                  fields = {
                    baseUrl = "https://api.nzbgeek.info";
                    apiPath = "/api";
                    apiKey = ref "nzbgeek/api-key";
                  };
                }
                {
                  name = "The Pirate Bay";
                  definition = "thepiratebay";
                  enable = true;
                  priority = 15;
                  sync_profile = "Standard";
                  fields = {
                    apiurl = "apibay.org";
                    top100 = 6;
                  };
                }
              ];
            };
          applications =
            keep
            // {
              sync_indexers = true;
              data = [
                {
                  name = "Sonarr";
                  type = "Sonarr";
                  sync_level = "fullSync";
                  fields = {
                    inherit prowlarrUrl;
                    baseUrl = "http://sonarr.sonarr.svc";
                    apiKey = ref "sonarr/api-key";
                    syncCategories = [5000 5010 5020 5030 5040 5045 5050 5090];
                    animeSyncCategories = [5070];
                    syncAnimeStandardFormatSearch = true;
                  };
                }
                {
                  name = "Radarr";
                  type = "Radarr";
                  sync_level = "fullSync";
                  fields = {
                    inherit prowlarrUrl;
                    baseUrl = "http://radarr.radarr.svc";
                    apiKey = ref "radarr/api-key";
                    syncCategories = [2000 2010 2020 2030 2040 2045 2050 2060 2070 2080 2090];
                  };
                }
                {
                  name = "Lidarr";
                  type = "Lidarr";
                  sync_level = "fullSync";
                  fields = {
                    inherit prowlarrUrl;
                    baseUrl = "http://lidarr.lidarr.svc";
                    apiKey = ref "lidarr/api-key";
                    syncCategories = [3000 3010 3030 3040 3050 3060];
                  };
                }
              ];
            };
        };

        seerr.main = {
          base_url = "http://seerr.seerr.svc";
          api_key = ref "seerr/api-key";
          main_settings = {
            application_title = "Seerr";
            default_permissions = 32;
            locale = "en";
            local_login = true;
            media_server_login = true;
            partial_requests_enabled = true;
            enable_special_episodes = false;
          };
          radarr_servers = {
            delete_unmanaged.enabled = true;
            data = [
              {
                name = "radarr";
                url = "http://radarr.radarr.svc:80";
                api_key = ref "radarr/api-key";
                active_profile = "HD-1080p";
                active_directory = "/tank/media/library/movies";
                tags = [];
                is_4k = false;
                default = true;
                minimum_availability = "released";
                sync_enabled = false;
                prevent_search = false;
              }
            ];
          };
          sonarr_servers = {
            delete_unmanaged.enabled = true;
            data = [
              {
                name = "sonarr";
                url = "http://sonarr.sonarr.svc:80";
                api_key = ref "sonarr/api-key";
                active_profile = "HD-1080p";
                active_directory = "/tank/media/library/shows";
                anime_profile = "Anime";
                anime_directory = "/tank/media/library/anime";
                tags = [];
                anime_tags = [];
                is_4k = false;
                default = true;
                enable_season_folders = false;
                sync_enabled = false;
                prevent_search = false;
              }
            ];
          };
          # No api_key: Configarr keeps Seerr's stored Jellyfin key.
          media_server = {
            type = "jellyfin";
            url = "http://jellyfin.jellyfin.svc:8096";
            libraries = ["Movies" "Shows"];
          };
        };
      };

      bazarrConfig.bazarr.instances.main = {
        base_url = "http://bazarr.bazarr.svc";
        api_key = ref "bazarr/api-key";
        general = {
          use_sonarr = true;
          use_radarr = true;
          serie_default_enabled = true;
          serie_default_profile = 1;
          movie_default_enabled = true;
          movie_default_profile = 1;
          minimum_score = 10;
          minimum_score_movie = 70;
          use_embedded_subs = true;
          subfolder = "current";
          upgrade_subs = true;
          adaptive_searching = true;
        };
        sonarr = {
          ip = "sonarr.sonarr.svc";
          port = 80;
          base_url = "";
          ssl = false;
          apikey = ref "sonarr/api-key";
        };
        radarr = {
          ip = "radarr.radarr.svc";
          port = 80;
          base_url = "";
          ssl = false;
          apikey = ref "radarr/api-key";
        };
        providers = {
          opensubtitlescom = {
            username = "lvdar";
            password = ref "bazarr/opensubtitles-password";
            use_hash = true;
            include_ai_translated = false;
            include_machine_translated = false;
          };
          embeddedsubtitles = {
            fallback_lang = "en";
            hi_fallback = true;
            prefer_embedded = false;
            timeout = 600;
            unknown_as_fallback = true;
            use_mediainfo = false;
          };
        };
        # original_format: Bazarr stores 0, and an omitted key would diff it to null every run.
        language_profiles = map (p: p // {original_format = 0;}) [
          {
            name = "default";
            languages = ["Dutch" "English"];
          }
          {
            name = "anime";
            languages = [
              {
                name = "English";
                audio_exclude = true;
              }
            ];
          }
          {
            name = "swedish";
            languages = ["English" "Swedish"];
          }
        ];
      };

      job = {
        schedule,
        image,
        args ? [],
        env ? {},
        volumeMounts,
        volumes,
      }: {
        inherit schedule;
        concurrencyPolicy = "Forbid";
        jobTemplate.spec = {
          activeDeadlineSeconds = 1800;
          template.spec = {
            restartPolicy = "OnFailure";
            hostUsers = false;
            enableServiceLinks = false;
            securityContext.seccompProfile.type = "RuntimeDefault";
            containers.sync = {
              inherit image args volumeMounts;
              env = lib.mapAttrs (_: value: {inherit value;}) ({TZ = "Europe/Amsterdam";} // env);
            };
            inherit volumes;
          };
        };
      };
    in {
      cosmos.k8s = {
        secrets.configarr = {
          configarr.data = {
            # JSON is YAML; the API keys are inline sops placeholders, so no !secret tags.
            "config.yml".template = builtins.toJSON configarr;
            # Configarr reads ./config/secrets.yml by default.
            "secrets.yml".template = "{}";
          };
          bazarr-configarr.data."configarr.yml".template = builtins.toJSON bazarrConfig;
        };

        isolation.configarr = {
          to = {
            sonarr = [8989];
            radarr = [7878];
            lidarr = [8686];
            prowlarr = [9696];
            seerr = [4055];
            bazarr = [6767];
          };
          internet = true;
        };

        applications.configarr.resources.cronJobs = {
          configarr.spec = job {
            schedule = "15 * * * *";
            image = "ghcr.io/raydak-labs/configarr:1.44.2";
            env = {
              STOP_ON_ERROR = "true";
              TELEMETRY_ENABLED = "false";
              DRY_RUN = lib.boolToString dryRun;
            };
            volumeMounts."/app/config" = {
              name = "config";
              readOnly = true;
            };
            volumes.config.secret.secretName = "configarr";
          };

          bazarr.spec = job {
            schedule = "45 * * * *";
            image = "ghcr.io/aldoborrero/configarr:0.6.0";
            args = lib.optional dryRun "--plan";
            # It writes .configarr-state.json next to its config, so /config is writable and the file comes in via subPath.
            volumeMounts = {
              "/config".name = "state";
              "/config/configarr.yml" = {
                name = "config";
                subPath = "configarr.yml";
                readOnly = true;
              };
            };
            volumes = {
              state.emptyDir = {};
              config.secret.secretName = "bazarr-configarr";
            };
          };
        };
      };
    };
  };
}
