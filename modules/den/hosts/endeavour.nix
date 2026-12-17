# endeavour — x86_64 media and services server (Dell Precision R7910: Xeon, Arc A310 transcode, NVMe scratch pool).
{
  den,
  inputs,
  ...
}: let
  meshAddress = "100.68.151.172";
in {
  den.hosts.x86_64-linux.endeavour = {
    users.nixos = {};
    inherit meshAddress;
    server = true;
    sshHostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN8dP163K/E3NFCJNu0xw4OS1JPGRq5bs5O07bn+6oif";
  };

  den.aspects.endeavour = {
    provides.to-users.homeManager = {...}: {
      cosmos.system.impermanence.persist.directories = ["dev"];
    };

    includes = with den.aspects; [
      core.boot
      core.impermanence
      services.nginx
      services.unbound
      services.remote-builder
      services.kanidm
      services.kanidm-login
      services.remote-desktop
      services.contest-desktop
      services.jellyfin
      services.kavita
      k8s.microbin
      k8s.paperless
      k8s.immich
      services.firefly
      services.traccar
      services.tile-traccar
      services.netbird.proxy-target
      # The knot is here: exports main's head for the behind-main alert.
      services.deploy-drift
      k8s.suwayomi
      k8s.flaresolverr
      services.ddns
      services.crowdsec.remote
      k8s.opencloud
      k8s.jellyfin
      services.typstnique
      services.gewisAoc
      services.tino
      services.gewisMinutesWatcher
      services.site
      services.cdrom
      hardware.ipmi-fancontrol
      services.ipmi-exporter
      services.arr.vpn
      services.arr.transmission
      services.arr.sabnzbd
      k8s.prowlarr
      k8s.radarr
      k8s.sonarr
      k8s.lidarr
      k8s.bazarr
      k8s.lingarr
      services.arr.jellyseerr
      services.transcode
      services.prometheus
      services.grafana
      services.loki
      services.alloy
      services.sanoid
      services.smartd
      services.zed
      services.attic
      # The `agent` user; termux.nix's `Host agent` points here.
      services.coding-agents
      services.restic
      services.tangled
      services.tangled.spindle
      k8s.pds
      k8s.minecraft
      services.minecraft.packs
      k8s.librechat
      k8s.taskchampion
      k8s.vaultwarden
      services.domjudge
      services.domjudge.sso
      services.domjudge.languages
      services.domjudge.contests
      services.k3s
      k8s.envoy-gateway
      k8s.cnpg
      k8s.gpu
      k8s.monitoring
      k8s.cluster-config
      services.kiwix
      services.regexr
    ];

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: {
      imports = [
        {
          options.cosmos.hardware.arcRenderNode = lib.mkOption {
            type = lib.types.str;
            readOnly = true;
            # By PCI slot, not renderD12x: render node numbers follow probe order and can move between boots.
            default = "/dev/dri/by-path/pci-0000:07:00.0-render";
            description = "The Arc A310's render node.";
          };
        }
        inputs.nixos-facter-modules.nixosModules.facter
        {
          facter.reportPath = ./_facter/endeavour.facter.json;
          # Pinned off, else a monitor at the next facter run puts every GPU driver in the initrd;
          # hardware.graphics.enable is set below.
          facter.detected.graphics.enable = false;
        }
        inputs.nixos-hardware.nixosModules.common-cpu-intel
        inputs.disko.nixosModules.disko
        ./_hw/endeavour/disko.nix
      ];

      cosmos.security.apparmor = {
        profiles = import ./_apparmor/endeavour.nix;
        # docker stays unconfined (docs/src/apparmor.md#pieces); these profiles only half-attach to it.
        disabledProfiles = ["containerd" "docker" "dockerd"];
      };
      # zfs-share runs exportfs for sharenfs datasets.
      security.apparmor.includes."local/zfs" = ''
        @{bin}/exportfs rPUx,
      '';

      # The firmware's power meter method needs an IPMI handler that never becomes ready: the probe
      # only logs ACPI errors and registers no hwmon.
      boot.blacklistedKernelModules = ["acpi_power_meter"];

      # DID of @lvdar.nl on this host's own PDS.
      cosmos.services.tangled.owner = "did:plc:wj6rsizbzc7fruoopsxg2k2a";

      cosmos.k8s.nodeAddress = meshAddress;

      # The allocated gid, pinned: k8s pods add it as a supplemental group.
      users.groups.media.gid = 987;

      # Generations churn fast here; the fleet's 30d retention outgrows the system disk.
      cosmos.system.nix.gcOlderThan = "7d";

      # Push what builds here (voyager's remote builds included), or CI rebuilds it.
      cosmos.services.attic.client.watchStore.enable = true;

      cosmos.services.tino.accentColour = "red";

      networking.hostId = "b8433556";

      # Deny the iDRAC NIC: its instant 169.254 address counts as online, and units that
      # need a real IPv4 then hit start-limit.
      networking.dhcpcd = {
        wait = "ipv4";
        denyInterfaces = ["idrac"];
      };

      # TLS terminates at gaia's netbird-proxy; no local vhosts.
      cosmos.networking.edgeTerminated = true;

      cosmos.services = {
        attic.dataDir = "/fast/atticd";
        loki.dataDir = "/tank/monitoring/loki";

        # Credentials are sops secrets — see docs/src/restore.md.
        restic.repository = "sftp:u649268@u649268.your-storagebox.de:/endeavour";

        tangled = {
          stateDir = "/tank/knot";
          spindle.stateDir = "/tank/spindle";
        };

        # Hardcodes the knot's on-disk layout and a DID: the first thing to
        # check when DeployBehind fires with main looking stale.
        deploy-drift.repository = "/tank/knot/repos/plc/a3/erncqfgkcxu3yl6fpjfmwf";
      };

      # The postgres dump dir is absent on purpose: restic appends it itself.
      cosmos.services.restic.paths = [
        "/persist/var/lib/kanidm"
        "/persist/var/lib/traccar"
        "/persist/var/lib/arr"
        "/persist/var/lib/grafana"
        # Holds the PLC rotation key that proves control of the DID.
        "/persist/var/lib/pds"
        # LibreChat (MongoDB + uploads).
        "/persist/var/lib/librechat"
        "/persist/var/db/mongodb"
        # typstnique's leaderboard.
        "/persist/var/lib/typstnique"
        # Convenience only: every replica holds the full list; encrypted.
        "/persist/var/lib/taskchampion-sync-server"
        # vaultwarden's nightly sqlite .backup; the live DB is not copied.
        "/persist/var/backup/vaultwarden"
        "/persist/home"
        # The sops age key (etc/sops-nix): every secret, the restic password and keys/zfs/tank included.
        "/persist/etc"
        # uid/gid map, so restored files keep their owners.
        "/persist/var/lib/nixos"
        # database.mv.db matters; the 1.4 GB around it is excluded.
        # suwayomi-downloads is re-fetched by the download-retry timer.
        "/persist/var/lib/suwayomi-server"
        "/tank/opencloud"
        "/tank/media/library/images"
        # sanoid snapshots live in the pool they protect; this survives the array.
        # Repos, sealed key store and the knot's SSH host key; the master key is in sops.
        "/tank/knot"
        # The mc-backup tarballs; the worlds themselves are in the hourly snapshots.
        "/tank/minecraft/backups"
      ];

      # max-jobs=auto (72) x cores=0 livelocks the host on memory; 8 x 8 bounds it to 64 compilers.
      nix.settings = {
        max-jobs = 8;
        cores = 8;
      };

      cosmos.services.netbird.client = {
        # Fixed port so unbound can forward the mesh domain to the agent
        # (else mesh names resolve to the edge). Not 5053: traccar owns it.
        dnsResolverAddress = "127.0.0.1:15353";

        # Advertises 192.168.2.0/24 to roaming peers; enables IP forwarding.
        routingFeatures = "server";
      };

      hardware = {
        intelgpu = {
          # i915, not xe: xe declines DG2 without force_probe and leaves the Arc to a udev race.
          # i915 loads in stage 1 and claims the card.
          driver = "i915";
          vaapiDriver = "intel-media-driver";
        };
        graphics.enable = true;
      };

      boot = {
        # Landlock ABI v9 (unix-socket rules) for the coding-agent sandbox needs >= 7.1.
        kernelPackages =
          lib.warnIf (lib.versionAtLeast pkgs.linuxPackages.kernel.version "7.1")
          "hosts/endeavour.nix: nixpkgs' default kernel is now >= 7.1; delete the linuxPackages_latest override"
          pkgs.linuxPackages_latest;

        # The 990 PRO fell off the bus leaving a low-power state (CSTS=0xffffffff, D3cold); keep it in PS0, ASPM off.
        kernelParams = ["nvme_core.default_ps_max_latency_us=0" "pcie_aspm=off"];

        # Cap ARC at 16 GiB: fast builds outrun ARC eviction and the watchdog resets the host.
        extraModprobeConfig = ''
          options zfs zfs_arc_max=17179869184
        '';
        supportedFilesystems = ["zfs"];
        zfs = {
          extraPools = ["tank" "fast"];
          forceImportRoot = false;
        };
      };

      services.zfs.autoScrub = {
        enable = true;
        interval = "*-*-1,15 02:30";
      };

      sops.secrets = {
        "keys/zfs/tank" = {};
        "keys/eweka".owner = config.cosmos.services.arr.sabnzbd.user;
      };

      cosmos.system.impermanence.device = "/dev/disk/by-label/nixos";

      # The host's postgres (firefly, attic) is enabled by several aspects; none owns its state dir.
      cosmos.system.impermanence.persist.directories = [
        {
          directory = "/var/lib/postgresql";
          user = "postgres";
          group = "postgres";
          mode = "0750";
        }
      ];

      cosmos.services = {
        # The fleet resolver: gives every peer oisd ad-blocking.
        unbound.mesh.enable = true;

        unbound.oisd = {
          enable = true;
          nsfw = true;
        };

        jellyfin = {
          openFirewall = true;
          vaapiDevice = config.cosmos.hardware.arcRenderNode;
        };

        # Runs are CPU-bound: 24 files a night, two at a time.
        transcode = {
          dryRun = false;
          maxPerRun = 24;
          parallel = 2;
          device = config.cosmos.hardware.arcRenderNode;
        };

        arr = {
          stateDir = "/var/lib/arr";
          mediaDir = "/tank/media";

          transmission.vpn.enable = true;

          sabnzbd = {
            vpn.enable = true;
            secretFiles = [config.sops.secrets."keys/eweka".path];
            extraSettings = {
              misc = {
                host_whitelist = "${config.networking.hostName}, sabnzbd.lvdar.nl";
                # Pause downloading below this: a full pool wedges every import.
                download_free = "150G";
              };
              servers.eweka = {
                displayname = "Eweka";
                name = "Eweka News Server";
                host = "news.eweka.nl";
              };
            };
          };

          vpn = {
            address = "10.2.0.2/32";
            dns = "10.2.0.1";
            peer = {
              publicKey = "D8Sqlj3TYwwnTkycV08HAlxcXXS3Ura4oamz8rB5ImM=";
              endpoint = "103.69.224.4:51820";
            };
            accessibleFrom = ["192.168.2.0/24"];
          };
        };

        traccar = {
          protocols = ["osmand" "gt06"];
          openFirewall = false;
        };

        # Each tag needs a Traccar device whose identifier is the tag's UUID
        # (the feeder logs it).
        tile-traccar = {
          email = "tile@lvdar.nl";
          # The phone carrying the Tile app; Traccar gets it via OsmAnd.
          ignoredTiles = ["p!fb79d495c0cb30211d73a246a5cc3c13"];
        };
      };

      cosmos.hardware.ipmi-fancontrol = {
        dynamic = true;
        minSpeed = 5;
        curve = 5.0;
        ignoreDevices = ["loc"];
      };

      systemd.services."zfs-decode-key" = {
        description = "Decode ZFS raw key from SOPS secret";
        partOf = ["zfs-import.target"];
        wantedBy = ["zfs-import.target"];
        before = ["zfs-import-tank.service"];
        unitConfig.DefaultDependencies = false;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          install -m 0700 -d /run/keys
          base64 -d ${config.sops.secrets."keys/zfs/tank".path} > /run/keys/zfs-tank.key
          chmod 0400 /run/keys/zfs-tank.key
        '';
        postStop = ''
          shred -u /run/keys/zfs-tank.key 2>/dev/null || rm -f /run/keys/zfs-tank.key
        '';
      };

      system.stateVersion = "24.11";
    };
  };
}
