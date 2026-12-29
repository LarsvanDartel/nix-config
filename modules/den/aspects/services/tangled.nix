# services.tangled — a self-hosted Tangled knot (knot2) and its spindle CI runner.
{
  den,
  inputs,
  ...
}: let
  defaultPort = 5555;
  # Not 2222 (sshd's port, core.ssh). knot2 serves git over SSH here in-process, without sshd;
  # gaia DNATs public :22 to it.
  defaultSshPort = 2223;
  defaultSpindlePort = 6555;

  # Public: served by describeKnot and the spindle's contact field.
  contactEmail = "lars@lvdar.nl";

  # Only these indexers may read private repos; unlisted, tangled.org never sees a new one.
  # See docs/src/notes/services-tangled.md#private-repositories.
  indexerDids = [
    "did:web:api.tangled.org"
    "did:web:mirror.tangled.network"
    "did:web:mirror.next.tangled.org"
  ];
  indexerMethods = [
    "org.tangled.space.listRepoOps"
    "com.atproto.sync.getRepo"
    "com.atproto.sync.getRecord"
    "com.atproto.sync.getBlocks"
    "com.atproto.sync.getBlob"
    "com.atproto.sync.listBlobs"
    "com.atproto.sync.getLatestCommit"
    "com.atproto.sync.getRepoStatus"
    "com.atproto.repo.describeRepo"
    "com.atproto.repo.getRecord"
    "com.atproto.repo.listRecords"
    "org.tangled.repo.listRecordVersions"
    "org.tangled.git.getArchive"
    "org.tangled.git.getBlame"
    "org.tangled.git.getBlob"
    "org.tangled.git.getBranch"
    "org.tangled.git.getDiff"
    "org.tangled.git.getEntry"
    "org.tangled.git.getTag"
    "org.tangled.git.getTree"
    "org.tangled.git.listBranches"
    "org.tangled.git.listCommits"
    "org.tangled.git.listLanguages"
    "org.tangled.git.listRefs"
    "org.tangled.git.listTags"
  ];
in {
  # Off all_follow nixpkgs: the spindle's microVM image sets options our nixpkgs has removed.
  tack.inputs.tangled = {
    url = "git+https://tangled.org/tangled.org/core";
    exclude_follow = ["nixpkgs"];
    group = "services";
  };

  den.aspects.services.tangled = {
    includes = [den.aspects.services.netbird.client];

    # Git clients can't do an IdP redirect; writes are authenticated by
    # the knot against ATProto identity.
    netbird-service = {host, ...}: {
      knot = {
        bearerAuth.enable = false;
        targets = [
          {
            peer = host.name;
            port = defaultPort;
          }
        ];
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

      cfg = config.cosmos.services.tangled;
      proxy = config.cosmos.services.netbird.client.proxy;

      proxyEnv = "/run/knot-rs-proxy.env";
      writeProxyEnv = pkgs.writeShellScript "knot-rs-proxy-env" ''
        addr="$(cat ${proxy.addressFile} 2>/dev/null || true)"
        if [ -n "$addr" ]; then
          printf 'KNOT_XRPC_TRUSTED_PROXY_HEADER=x-forwarded-for\nKNOT_XRPC_TRUSTED_PROXIES=%s\n' "$addr"
        fi >${proxyEnv}
      '';
    in {
      imports = [inputs.tangled.nixosModules.knot-rs];

      options.cosmos.services.tangled = {
        owner = mkOption {
          type = str;
          example = "did:plc:xxxxxxxxxxxxxxxxxxxxxxxx";
          description = "The DID that owns this knot, from the Tangled settings page. No default: a wrong identity refuses every push.";
        };

        hostname = mkOption {
          type = str;
          default = "knot.lvdar.nl";
          description = "Public name and the knot's did:web; must match what gaia publishes.";
        };

        port = mkOption {
          type = port;
          default = defaultPort;
          description = "HTTP listener, reached over the mesh by netbird-proxy.";
        };

        sshPort = mkOption {
          type = port;
          default = defaultSshPort;
          description = "The knot's own SSH listener; gaia DNATs public :22 here.";
        };

        stateDir = mkOption {
          type = str;
          example = "/srv/knot";
          description = ''
            Repositories, the sealed key store and the knot's SSH host key; its own ZFS dataset.
            Not in persist.directories: see docs/src/notes/services-tangled.md#state-directories.
          '';
        };
      };

      config = {
        # The master key unseals the per-repo signing keys; sops is its
        # off-server backup, and the sealed store is useless without it.
        sops.secrets."knot/env" = {};
        # knot-migrate's archive of the old knot's per-repo keys, which the repos' did:plc documents
        # rotate on; without it the plc reconciler gives up on every migrated repo.
        sops.secrets."knot/repo-signing-keys" = {
          owner = config.services.tangled.knot-rs.user;
          restartUnits = ["knot-rs.service"];
        };

        services.tangled.knot-rs = {
          enable = true;
          inherit (cfg) stateDir;
          openFirewall = false;
          environmentFile = config.sops.secrets."knot/env".path;

          settings = {
            server = {
              inherit (cfg) hostname;
              admins = [cfg.owner];
              listen_addr = "0.0.0.0:${toString cfg.port}";
              ssh_listen_addr = "[::]:${toString cfg.sshPort}";
            };
            atproto = {
              plc_directory = "https://plc.directory";
              repo_signing_keys = config.sops.secrets."knot/repo-signing-keys".path;
            };
            contact.email = contactEmail;
            # knot2 serves only `/` as HTML; repositories are browsed on the appview.
            homepage.path = "${./_tangled/homepage.html}";
            # The GitHub mirror cannot push sha256 repositories; the module defaults to sha256.
            git.object_format = "sha1";
            # TLS ends at netbird-proxy, so there is no certificate for h3.
            tls.http3 = false;
            sync.indexers =
              map (did: {
                inherit did;
                lxm = indexerMethods;
              })
              indexerDids;
          };
        };

        # Rate-limit visitors, not netbird-proxy. "+": the sandbox cannot write /run; "-": systemd reads
        # environment files per command, so ExecStartPre runs before the file exists.
        systemd.services.knot-rs.serviceConfig = lib.mkIf (proxy.reporter != null) {
          ExecStartPre = ["+${writeProxyEnv}"];
          EnvironmentFile = ["-${proxyEnv}"];
        };
        cosmos.services.netbird.client.proxy.restartUnits = ["knot-rs.service"];

        cosmos.services.netbird.client.exposedPorts = [cfg.port cfg.sshPort];
      };
    };
  };

  # The CI runner, separate so a host can carry repositories without building them.
  den.aspects.services.tangled.spindle = {
    includes = [
      den.aspects.services.tangled
      den.aspects.services.attic.client
    ];

    # The appview calls it service-to-service; can't follow a redirect.
    netbird-service = {host, ...}: {
      spindle = {
        bearerAuth.enable = false;
        targets = [
          {
            peer = host.name;
            port = defaultSpindlePort;
          }
        ];
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.types) ints port str;

      cfg = config.cosmos.services.tangled;
      sCfg = cfg.spindle;

      # Upstream's guest (4 GiB, 2 vCPUs, 24 GiB disk) is too small for a NixOS closure. The disk
      # volume is the build's whole writable surface; limits.total.diskMiB never resizes a guest.
      guestImage =
        pkgs.runCommand "spindle-nixos-image-${toString sCfg.guestMemoryMiB}mib" {
          nativeBuildInputs = [pkgs.jq];
        } ''
          base=${inputs.tangled.packages.${pkgs.stdenv.hostPlatform.system}.spindle-nixos-image}
          mkdir -p "$out"
          jq '.memoryMiB = ${toString sCfg.guestMemoryMiB}
              | .vcpus = ${toString sCfg.guestVcpus}
              | .volumes |= map(.sizeMiB = ${toString sCfg.guestDiskMiB})' \
            "$base/spec.json" > "$out/spec.json"
          ln -s "$base/kernel"     "$out/kernel"
          ln -s "$base/initrd"     "$out/initrd"
          ln -s "$base/store-disk" "$out/store-disk"
        '';
    in {
      imports = [inputs.tangled.nixosModules.spindle];

      options.cosmos.services.tangled.spindle = {
        hostname = mkOption {
          type = str;
          default = "spindle.lvdar.nl";
          description = "Public name, covered by the existing *.lvdar.nl wildcard.";
        };

        guestMemoryMiB = mkOption {
          type = ints.positive;
          default = 16384;
          description = "RAM per pipeline microVM, MiB; upstream's 4 GiB OOMs a NixOS eval. See docs/src/notes/services-tangled.md#guest-sizing.";
        };

        guestDiskMiB = mkOption {
          type = ints.positive;
          default = 65536;
          description = "Writable volume per pipeline microVM, MiB: store, eval cache and workspace. Sparse, thrown away per run.";
        };

        guestVcpus = mkOption {
          type = ints.positive;
          default = 32;
          description = "vCPUs per pipeline microVM; limits.total caps the host-wide sum.";
        };

        port = mkOption {
          type = port;
          default = defaultSpindlePort;
          description = "Free on this host; reached over the mesh by netbird-proxy.";
        };

        stateDir = mkOption {
          type = str;
          example = "/srv/spindle";
          description = ''
            Repository checkouts only; the guests' disks go to overlayDir.
            Not in persist.directories: see docs/src/notes/services-tangled.md#state-directories.
          '';
        };

        overlayDir = mkOption {
          type = str;
          example = "/fast/spindle";
          description = "Mount point for the guests' disks: heavy random writes, thrown away per run.";
        };

        workflowTimeout = mkOption {
          type = str;
          default = "120m";
          description = "Wall clock per workflow, including the slot wait; upstream's 5m kills a cold NixOS build mid-way.";
        };
      };

      config = {
        systemd.tmpfiles.rules = [
          "d ${sCfg.stateDir} 0750 root root - -"

          # A crash leaves the guests' disks behind. Keep the `!` (boot only): a switch would delete those in use.
          "D! ${sCfg.overlayDir} 0755 root root - -"

          # An empty imageDir fails every workflow silently; interpolating the derivation keeps the image a GC root.
          "L+ ${config.services.tangled.spindle.pipelines.microvm.imageDir}/nixos - - - - ${guestImage}"
        ];

        # Unmounted, the guests' disks would fill the root filesystem.
        systemd.services.spindle.serviceConfig.ExecStartPre = [
          "${pkgs.util-linux}/bin/mountpoint ${sCfg.overlayDir}"
        ];

        sops.secrets = {
          "spindle/key" = {};
          "spindle/oidc".generate = {
            rule = "script";
            script = "openssl ecparam -name prime256v1 -genkey -noout";
          };
        };

        services.tangled.spindle = {
          enable = true;

          # The key behind the spindle's did:web document; the spindle never makes one.
          keyPath = config.sops.secrets."spindle/key".path;
          contact.email = contactEmail;

          # Issuer for workflow ID tokens; k8s.registry trusts it for CI pushes.
          oidc = {
            issuer = "https://${sCfg.hostname}";
            keyPath = config.sops.secrets."spindle/oidc".path;
          };

          server = {
            inherit (cfg) owner;
            inherit (sCfg) hostname;
            listenAddr = "0.0.0.0:${toString sCfg.port}";
            repoDir = "${sCfg.stateDir}/repos";

            # Not upstream's default 127.0.0.1:9091. 9501: see services/node-exporter.nix.
            metricsListenAddr = "127.0.0.1:9501";

            # The tangled.org web app calls the spindle from the browser, logs websocket included;
            # only that origin, not upstream's "*".
            corsOrigins = ["https://tangled.org"];
          };

          pipelines.microvm = {
            inherit (sCfg) overlayDir;
            # Totals are maxJobCount guests' worth, so a further workflow queues instead of overcommitting.
            limits.total = let
              jobs = config.services.tangled.spindle.server.maxJobCount;
            in {
              memoryMiB = jobs * sCfg.guestMemoryMiB;
              vcpus = jobs * sCfg.guestVcpus;
              diskMiB = jobs * sCfg.guestDiskMiB;
            };
          };

          pipelines.workflowTimeout = sCfg.workflowTimeout;

          # Any non-empty bucket registers the S3 store without checking credentials, adding ~19 s
          # of EC2 IMDS timeouts per run.
          artifactStores.s3.bucket = "";
          mill.artifactStore = "disk";

          # The guest's only substituter is the spindle's host-side proxy, so without cache.nixos.org
          # every pipeline builds nixpkgs from stage0.
          pipelines.nixCache = {
            readUrls = [
              "https://cache.nixos.org"
              config.cosmos.services.attic.client.endpoint
            ];
            trustedPublicKeys =
              ["cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="]
              ++ lib.lists.optional
              (config.cosmos.services.attic.client.publicKey != null)
              config.cosmos.services.attic.client.publicKey;

            # uploadUrl deliberately unset: "daemon" would let a fork's
            # pull_request pipeline push paths into the fleet's cache.
          };
        };

        cosmos.system.impermanence.persist.directories = [
          {
            directory = "/var/lib/spindle";
            user = "root";
            group = "root";
            mode = "0750";
          }
        ];

        cosmos.services.netbird.client.exposedPorts = [sCfg.port];
      };
    };
  };
}
