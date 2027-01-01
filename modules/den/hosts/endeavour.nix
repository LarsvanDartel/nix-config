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
    meshAddress6 = "fd76:eec9:be98:fa33:477c:32a6:d913:f752";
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
      services.edge-tunnel.client
      services.dot.tunnel
      services.nat64
      services.own-network
      services.remote-builder
      services.kanidm
      services.kanidm-login
      services.kavita
      k8s.microbin
      k8s.paperless
      k8s.immich
      k8s.firefly
      k8s.traccar
      k8s.find-hub
      # The knot is here: exports main's head for the behind-main alert.
      services.deploy-drift
      k8s.suwayomi
      k8s.flaresolverr
      services.ddns
      services.crowdsec.remote
      k8s.opencloud
      k8s.jellyfin
      k8s.typstnique
      k8s.undertow
      k8s.tino
      k8s.site
      services.cdrom
      hardware.ipmi-fancontrol
      services.ipmi-exporter
      k8s.downloads
      k8s.prowlarr
      k8s.radarr
      k8s.sonarr
      k8s.lidarr
      k8s.soularr
      k8s.bazarr
      k8s.lingarr
      k8s.seerr
      k8s.configarr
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
      k8s.minecraft-packs
      k8s.librechat
      k8s.taskchampion
      k8s.vaultwarden
      k8s.domjudge
      services.k3s
      k8s.cilium
      k8s.envoy-gateway
      k8s.cnpg
      k8s.sops-secrets
      k8s.cert-manager
      k8s.gpu
      k8s.monitoring
      k8s.cluster-config
      k8s.registry
      k8s.kiwix
      k8s.zigbee2mqtt
      k8s.home-assistant
      k8s.music-assistant
      services.telstar-feed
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
        # usermod/groupmod: unconfined pods' entrypoints run them on their own /etc (docs/src/apparmor.md#traps).
        disabledProfiles = ["containerd" "docker" "dockerd" "groupmod" "mkfs-fat" "mtools" "sfdisk" "usermod"];
      };
      # Builds of disk images check the FAT partition they made.
      security.apparmor.includes."local/fsck.fat" = ''
        owner /build/** r,
      '';
      # zfs-share runs exportfs, which needs nscd; load-key reads zfs-decode-key's keyfile (_hw/endeavour/disko.nix).
      # `zfs create` by hand makes its mountpoint on `fast`; at boot zfs-mount runs before the policy loads.
      security.apparmor.includes."local/zfs" = ''
        @{bin}/exportfs rPUx,
        @{run}/nscd/socket rw,
        /run/keys/zfs-tank.key r,
        /fast/*/ rw,
        /var/lib/rancher/k3s/*/ rw,
      '';

      # The firmware's power meter method needs an IPMI handler that never becomes ready: the probe
      # only logs ACPI errors and registers no hwmon.
      boot.blacklistedKernelModules = ["acpi_power_meter"];

      # DID of @lvdar.nl on this host's own PDS.
      cosmos.services.tangled.owner = "did:plc:wj6rsizbzc7fruoopsxg2k2a";

      cosmos.k8s.nodeAddress = meshAddress;

      # Generations churn fast here; the fleet's 30d retention outgrows the system disk.
      cosmos.system.nix.gcOlderThan = "7d";

      # Push what builds here (voyager's remote builds included), or CI rebuilds it.
      cosmos.services.attic.client.watchStore.enable = true;

      networking.hostId = "b8433556";

      # Deny the iDRAC NIC: its instant 169.254 address counts as online, and units that
      # need a real IPv4 then hit start-limit.
      networking.dhcpcd = {
        wait = "ipv4";
        denyInterfaces = ["idrac"];
      };

      # TLS terminates at gaia's netbird-proxy; no local vhosts.
      cosmos.networking.edgeTerminated = true;

      cosmos.networking.homeUplink = "eno1";

      cosmos.services = {
        attic.dataDir = "/fast/atticd";
        loki.dataDir = "/tank/monitoring/loki";

        # Credentials are sops secrets — see docs/src/restore.md.
        restic.repository = "sftp:u649268@u649268.your-storagebox.de:/endeavour";

        tangled = {
          stateDir = "/tank/knot";
          spindle = {
            stateDir = "/tank/spindle";
            overlayDir = "/fast/spindle";
          };
        };

        app-ingress.publish = true;

        # Hardcodes the knot's on-disk layout and a DID: the first thing to
        # check when DeployBehind fires with main looking stale.
        deploy-drift.repository = "/tank/knot/repos/plc/a3/erncqfgkcxu3yl6fpjfmwf";
      };

      # The postgres dump dir is absent on purpose: restic appends it itself.
      cosmos.services.restic.paths = [
        "/persist/var/lib/kanidm"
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
        # The sops age key (etc/sops-nix): every secret, the restic password and zfs/tank included.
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

        # Dedup at night, not on write: hashing every added file competes with k3s for the system SSD.
        auto-optimise-store = false;

        build-dir = "/fast/nix-build";
      };
      # Root-owned 0755: nix refuses a build-dir others can write to. 7d as nix's own rule for its default.
      systemd.tmpfiles.rules = ["d /fast/nix-build 0755 root root 7d -"];
      nix.optimise = {
        automatic = true;
        # Clear of the nightly backups and transcode's start.
        dates = "05:30";
      };

      cosmos.services.netbird.client = {
        # Fixed port so unbound can forward the mesh domain to the agent
        # (else mesh names resolve to the edge).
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
        # Landlock ABI v9 (unix-socket rules) for the coding-agent sandbox needs >= 7.1; zfs 2.4.5 does not support 7.4.
        kernelPackages =
          lib.warnIf (lib.versionAtLeast pkgs.linuxPackages.kernel.version "7.1")
          "hosts/endeavour.nix: nixpkgs' default kernel is now >= 7.1; delete the linuxPackages_7_3 override"
          lib.warnIf (!pkgs.linuxPackages_latest.${config.boot.zfs.package.kernelModuleAttribute}.meta.broken)
          "hosts/endeavour.nix: zfs now supports linuxPackages_latest; use it instead of linuxPackages_7_3"
          pkgs.linuxPackages_7_3;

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
        # The for-users stage is the only sops install that runs ahead of zfs-import; the main one waits for local-fs.
        "zfs/tank".neededForUsers = true;
      };

      cosmos.system.impermanence.device = "/dev/disk/by-label/nixos";

      # Only attic's database may live here: the dataset has sync off (_hw/endeavour/disko.nix).
      services.postgresql.dataDir = "/fast/postgresql/${config.services.postgresql.package.psqlSchema}";

      cosmos.services = {
        # The fleet resolver: gives every peer oisd ad-blocking.
        unbound.mesh.enable = true;

        unbound.oisd = {
          enable = true;
          nsfw = true;
        };

        # Runs are CPU-bound: 24 files a night, two at a time.
        transcode = {
          dryRun = false;
          maxPerRun = 24;
          parallel = 2;
          device = config.cosmos.hardware.arcRenderNode;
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
        after = ["sops-install-secrets-for-users.service"];
        wants = ["sops-install-secrets-for-users.service"];
        unitConfig.DefaultDependencies = false;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          install -m 0700 -d /run/keys
          base64 -d ${config.sops.secrets."zfs/tank".path} > /run/keys/zfs-tank.key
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
