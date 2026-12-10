# endeavour — x86_64 media and services server (Dell Precision R7910: Xeon, Arc A310 transcode, NVMe scratch pool).
{
  den,
  inputs,
  lib,
  ...
}: let
  createPort = 25565;
  # Simple Voice Chat (in the create pack).
  voicePort = 24454;

  # Per-server kanidm groups, checked against X-NetBird-Groups.
  minecraftAccess = {
    create = ["netbird-minecraft-create" "netbird-minecraft-control"];
  };
  # The gate group (netbird-minecraft-control) and one per server.
  minecraftGroups = lib.unique (lib.concatLists (lib.attrValues minecraftAccess));
in {
  den.hosts.x86_64-linux.endeavour = {
    users.nixos = {};
    meshAddress = "100.68.151.172";
    server = true;
    sshHostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN8dP163K/E3NFCJNu0xw4OS1JPGRq5bs5O07bn+6oif";
  };

  den.aspects.endeavour = {
    provides.to-users.homeManager = {...}: {
      cosmos.system.impermanence.persist.directories = ["dev"];
    };

    # Own gate, not an *arr one: shared with people who administer nothing else.
    kanidm-provision =
      lib.foldl' lib.recursiveUpdate {}
      (map (import ../aspects/services/_netbird-groups.nix) minecraftGroups);

    netbird-service = {host, ...}: let
      targets = port: [
        {
          peer = host.name;
          inherit port;
        }
      ];
    in {
      # Gate is wider than the default because the service authorises per
      # server from the stamped groups.
      minecraft-control.bearerAuth.groups = minecraftGroups;

      # A game client can't follow an IdP redirect; the whitelist is the access control.
      minecraft-create = {
        domain = "create.lvdar.nl";
        mode = "tcp";
        listenPort = createPort;
        bearerAuth.enable = false;
        targets = targets createPort;
      };

      # A broken voice port is silent while the game still works. L4 routes by listen port,
      # so the client's default (game address, this port) lands here.
      minecraft-create-voice = {
        domain = "create-voice.lvdar.nl";
        mode = "udp";
        listenPort = voicePort;
        bearerAuth.enable = false;
        targets = targets voicePort;
      };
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
      services.microbin
      services.paperless
      services.immich
      services.firefly
      services.traccar
      services.tile-traccar
      services.netbird.proxy-target
      # The knot is here: exports main's head for the behind-main alert.
      services.deploy-drift
      services.suwayomi
      services.flaresolverr
      # Lets gaia's crowdsec whitelist name home.lvdar.nl instead of a
      # drifting literal.
      services.ddns
      # Reads the proxied vhosts' logs; bans land on gaia's edge.
      services.crowdsec.remote
      services.opencloud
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
      services.arr.prowlarr
      services.arr.radarr
      services.arr.sonarr
      services.arr.lidarr
      services.arr.bazarr
      services.arr.lingarr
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
      services.pds
      services.minecraft
      services.minecraft.control
      services.minecraft.packs
      services.librechat
      services.taskchampion
      services.vaultwarden
      services.domjudge
      services.domjudge.sso
      services.domjudge.languages
      services.domjudge.contests
      services.kiwix
      services.regexr
    ];

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      # By PCI slot, not renderD12x: render node numbers follow probe order and can move between boots.
      arcRenderNode = "/dev/dri/by-path/pci-0000:07:00.0-render";
    in {
      imports = [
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
      # The arr VPN namespace (ip netns add/exec), and zfs-share's exportfs for sharenfs datasets.
      security.apparmor.includes = {
        "local/ip" = ''
          mount options=(rw, rprivate) -> @{run}/netns/,
          @{bin}/xtables-nft-multi rPUx,
          @{bin}/wg rPUx,
        '';
        "local/zfs" = ''
          @{bin}/exportfs rPUx,
        '';
      };

      # Keep the UEFI boot defaults; gaia's legacy settings don't apply here
      # (no bios_grub partition, and /dev/sda is a tank SAS member).

      # The firmware's power meter method needs an IPMI handler that never becomes ready: the probe
      # only logs ACPI errors and registers no hwmon.
      boot.blacklistedKernelModules = ["acpi_power_meter"];

      # DID of @lvdar.nl on this host's own PDS.
      cosmos.services.tangled.owner = "did:plc:wj6rsizbzc7fruoopsxg2k2a";

      # Generations churn fast here; the fleet's 30d retention outgrows the system disk.
      cosmos.system.nix.gcOlderThan = "7d";

      # Push what builds here (voyager's remote builds included), or CI rebuilds it.
      cosmos.services.attic.client.watchStore.enable = true;

      cosmos.services.tino.accentColour = "red";

      # Whitelist UUIDs from world/players/data; the UUID is the identity,
      # the name a mutable label.
      cosmos.services.minecraft.servers.create = {
        port = createPort;
        motd = "lvdar.nl — Create";

        # Hand-synced with packs/create/pack.toml [versions] in the modpacks
        # repo; bump both together.
        package = pkgs.neoforgeServers.neoforge-1_21_1-21_1_259;
        modpack = pkgs.modpacks.create.server;

        # ~150 mods; the 6 GiB default is a vanilla-sized heap.
        heapGiB = 10;

        whitelist = {
          Svenie23 = "1fd240dc-faa7-4a34-a12b-5465dec604d1";
          DeProGamer2015 = "584d73d3-c9e5-4d75-9fba-9c35d41531e7";
          DutchRD = "7239bc30-af4e-482c-9434-7ce3005cb917";
          Netwerk2009 = "88392a55-9cbc-4311-9fe1-9945a16abf72";
          PittyPfert = "f2bfe527-e914-4d2b-b72b-3f1708452082";
        };
        operators = {};
      };

      # Gate group alone shows an empty page; the per-server groups in minecraftAccess
      # decide which servers a user gets.
      cosmos.services.minecraft.control = {
        enable = true;
        access = minecraftAccess;
      };

      networking.hostId = "b8433556";

      # Deny the iDRAC NIC: its instant 169.254 address counts as online, and units that
      # need a real IPv4 then hit start-limit.
      networking.dhcpcd = {
        wait = "ipv4";
        denyInterfaces = [
          "idrac"
          # The *arr container's veth/bridge have static addressing.
          "veth-*"
          "arr-br"
        ];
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

      # TaskChampion's only authentication (the port is published). In
      # hosts/common so voyager shares it.
      cosmos.services.taskchampion.clientIdFile =
        config.sops.secrets."keys/taskwarrior/client-id".path;

      # The postgres dump dir is absent on purpose: restic appends it itself.
      cosmos.services.restic.paths = [
        "/persist/var/lib/kanidm"
        "/persist/var/lib/traccar"
        "/persist/var/lib/arr"
        "/persist/var/lib/grafana"
        # Holds the PLC rotation key that proves control of the DID.
        "/persist/var/lib/pds"
        "/persist/var/lib/opencloud"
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
        # The sops age key (etc/sops-nix) decrypts keys/zfs/tank: without it
        # nothing else (including /tank) is restorable.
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
        # Same as the knot.
        "/tank/minecraft"
      ];

      # 60s, not roles/server.nix's 20s: the watchdog hard-resets the host mid-build. Same as pioneer.
      systemd.settings.Manager.RuntimeWatchdogSec = lib.mkForce "60s";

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

        # Simple Voice Chat; TCP ports come from each service's aspect.
        exposedUdpPorts = [voicePort];
      };

      hardware = {
        intelgpu = {
          # i915, not xe: xe declines DG2 without force_probe and leaves the Arc to a udev race.
          # i915 loads in stage 1 and claims the card.
          driver = "i915";
          vaapiDriver = "intel-media-driver";
          enableHybridCodec = true;
        };
        graphics.enable = true;
      };

      boot = {
        kernelParams = ["nohibernate"];
        # Landlock ABI v9 (unix-socket rules) for the coding-agent sandbox needs >= 7.1.
        kernelPackages =
          lib.warnIf (lib.versionAtLeast pkgs.linuxPackages.kernel.version "7.1")
          "hosts/endeavour.nix: nixpkgs' default kernel is now >= 7.1; delete the linuxPackages_latest override"
          pkgs.linuxPackages_latest;

        # Cap ARC at 16 GiB: fast builds outrun ARC eviction and the watchdog resets the host.
        extraModprobeConfig = ''
          options zfs zfs_arc_max=17179869184
        '';
        supportedFilesystems = ["vfat" "zfs"];
        zfs = {
          extraPools = ["tank" "fast"];
          forceImportRoot = false;
        };
      };

      services.zfs = {
        autoScrub = {
          enable = true;
          interval = "*-*-1,15 02:30";
        };
        trim.enable = true;
      };

      sops.secrets = {
        "keys/zfs/tank" = {};
        "keys/proton/private-key" = {};

        "keys/taskwarrior/client-id".sopsFile = "${builtins.toString inputs.nix-secrets}/hosts/common/secrets.yaml";
        "keys/eweka".owner = config.cosmos.services.arr.sabnzbd.user;
      };

      cosmos.system.impermanence = {
        device = "/dev/disk/by-label/nixos";
        persist.directories = [
          {
            directory = "/var/lib/arr";
            user = "root";
            group = "media";
            mode = "0770";
          }
        ];
      };

      cosmos.services = {
        # The fleet resolver: gives every peer oisd ad-blocking.
        unbound.mesh.enable = true;

        unbound.oisd = {
          enable = true;
          nsfw = true;
        };

        # /tank is outside the persist layer on purpose: the pool is durable.
        opencloud.dataDir = "/tank/opencloud";

        jellyfin = {
          openFirewall = true;
          vaapiDevice = arcRenderNode;
        };

        paperless.ai.enable = true;
        immich = {
          mediaDir = "/tank/media/library/images";
          accelerationDevices = [arcRenderNode];
        };

        ddns.enable = true;

        suwayomi = {
          basicAuth.enable = true;
          # Not cosmos.user.name: "nixos" is the deploy account here.
          basicAuth.username = "lvdar";
          # libcef SIGTRAPs inside the FHS wrapper (exit 133) and takes the server down;
          # there is no --no-sandbox knob.
          webview.enable = false;

          # Loopback: flaresolverr is unauthenticated.
          flareSolverrUrl = "http://127.0.0.1:8191";
          # Not /tank: the aspect persists downloadsDir, so a /persist bind
          # mount would land it on the root disk anyway.
          downloadsDir = "/var/lib/suwayomi-downloads";
          homeLink = "/home/${config.cosmos.user.name}/manga";

          # Comick rate-limits past the downloader's three tries; see the
          # aspect for why it dequeues rather than restarts.
          downloadRetry.enable = true;
        };

        # The backlog outgrows 8 files a night and runs are CPU-bound: 24 files, two at a time.
        transcode = {
          dryRun = false;
          maxPerRun = 24;
          parallel = 2;
          device = arcRenderNode;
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
                # Pause downloading below this: a REMUX batch once filled the pool and wedged every import.
                download_free = "150G";
              };
              servers.eweka = {
                displayname = "Eweka";
                name = "Eweka News Server";
                host = "news.eweka.nl";
              };
            };
          };

          vpn = let
            name = "arr";
            privateKeyFile = config.sops.secrets."keys/proton/private-key".path;
            postUp = pkgs.writeShellApplication {
              name = "${name}-postup";
              runtimeInputs = with pkgs; [wireguard-tools iproute2];
              text = ''
                ip netns exec ${name} wg set ${name}0 private-key <(cat ${privateKeyFile})
              '';
            };
            configDir = pkgs.writeTextFile {
              name = "config-${name}";
              executable = false;
              destination = "/${name}.conf";
              text = ''
                [Interface]
                Address = 10.2.0.2/32
                DNS = 10.2.0.1

                [Peer]
                PublicKey = D8Sqlj3TYwwnTkycV08HAlxcXXS3Ura4oamz8rB5ImM=
                AllowedIPs = 0.0.0.0/0, ::/0
                Endpoint = 103.69.224.4:51820
              '';
            };
            configFile = configDir + "/${name}.conf";
          in {
            inherit name configFile;
            accessibleFrom = ["192.168.2.0/24"];
            postUp = postUp + "/bin/${name}-postup";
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
        unitConfig.DefaultDependencies = false;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          install -m 0700 -d /run/keys
          base64 -d /run/secrets/keys/zfs/tank > /run/keys/zfs-tank.key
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
