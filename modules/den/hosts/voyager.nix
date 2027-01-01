# voyager — x86_64 Framework Laptop 12, the only workstation (hardware module in _hw/voyager/).
{
  den,
  inputs,
  ...
}: let
  inherit (import ../aspects/core/_networks.nix {inherit inputs;}) nat64Prefix;
in {
  den.hosts.x86_64-linux.voyager = {
    users.lvdar = {};
    meshAddress = "100.68.60.163";
    meshAddress6 = "fd76:eec9:be98:fa33:6995:c8c8:7fb0:f079";
    sshHostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDVfDaFhgvfE2K47EGx8P+eL6od9H/oFKQZNeXvfr6Uh";
    # AppArmor's load cost lands on every daily boot here; see docs/src/apparmor.md#apparmor.
    excludes = with den.aspects; [core.apparmor];
  };

  den.aspects.voyager = {
    includes = with den.aspects; [
      core.boot
      core.impermanence
      roles.desktop
      roles.gaming
      desktop.niri
      desktop.umbriel
      desktop.greetd.noctalia
      desktop.luciole
      desktop.tablet
      desktop.input-focus
      desktop.wifi
      services.containers
      services.eac-boot
      services.netbird.client
      services.netbird-gewis
      services.eduvpn
      services.fleet-dns
      services.lan-devices
      # Not node-exporter: a sleeping laptop would sit permanently "target down".
      services.alloy
      services.remote-builder.client
      hardware.displaylink
      hardware.v4l2loopback
      hardware.flipperzero
    ];

    provides.lvdar = {
      includes = with den.aspects; [
        roles.desktop-home
        home.minecraft
        home.farmer-was-replaced
        home.geforce-now
        home.undertow
        home.tino
        home.kanidm
        home.kubectl
        home.k9s
        home.mcrl2
        home.claude
        home.oh-my-pi
        home.taskwarrior
        home.catt
        home.network-displays
        home.zathura
        home.thunderbird
        home.libreoffice
        home.zotero
        home.opencloud
        home.obs-studio
        home.which-key
        home.freecad
        home.orca-slicer
        home.simplelogin
        home.rbw
        home.xournalpp
        home.rnote
        home.krita
        home.remmina
        home.lock-update
      ];

      homeManager = {
        pkgs,
        lib,
        ...
      }: {
        cosmos = {
          # RSA 2048: iDRAC's OpenSSH 6.6 can't parse ed25519, and iDRAC 7/8 rejects 4096-bit keys (Dell KB 000142481).
          cli.programs.ssh.identities = ["idrac"];

          desktops = {
            wallpapers.pinned = "frieren-26167512.jpg";
            displays.profiles = lib.concatMap (f: (lib.importTOML f).profile) (lib.filesystem.listFilesRecursive ./_hw/voyager/displays);
          };

          gaming.launchers.minecraft.mcsr.enable = true;

          programs = {
            zathura.defaultApplication = true;
            xournalpp.defaultApplication = true;
            mpv.defaultApplication = true;
            thunderbird.defaultApplication = true;
            luciole.defaultApplication = true;
            obs-studio = {
              plugins = with pkgs.obs-studio-plugins; [
                advanced-scene-switcher
                input-overlay
                obs-advanced-masks
                obs-backgroundremoval
                obs-composite-blur
                obs-move-transition
                obs-source-clone
                obs-source-record
                obs-stroke-glow-shadow
                obs-tuna
                obs-mute-filter
                obs-pipewire-audio-capture
                obs-vkcapture
                obs-vaapi
                wlrobs
                droidcam-obs
              ];
            };
            lock-update.repos = {
              site.url = "git@knot.lvdar.nl:did:plc:bg5zheycdntqjciim7utj4p2";
              launchpad.url = "git@knot.lvdar.nl:did:plc:3l35i5iht5tqeoeqlfxzgkls";
              modpacks.url = "git@knot.lvdar.nl:did:plc:lz6wnhglzbatsbxadexhf3bx";
              typstnique = {
                url = "git@knot.lvdar.nl:did:plc:6a3m23qfarmtw43jgrzvwbcy";
                checks = ["nix flake check" "nix build"];
              };
              undertow = {
                url = "git@knot.lvdar.nl:did:plc:purgmveb25strpy4u2dgdbi2";
                checks = ["nix flake check" "nix build .#image"];
              };
              tile-traccar = {
                url = "git@knot.lvdar.nl:did:plc:becwtf6zuchk6brq4ffzelxc";
                checks = ["nix build .#image"];
              };
            };
          };

          system.impermanence.persist.directories = [
            "nix-config"
            "nix-secrets"
            "dev"
            "school"
            "Videos"
            ".config/Code"
            "balatro"
            ".cache/vulnix"
          ];
        };

        programs.ssh.settings."es-pynq047.ics.ele.tue.nl".setEnv = "TERM=xterm-256color";

        # A jump through pioneer: the BMC's sshd must only be reachable from
        # the host in front of it.
        programs.ssh.settings."idrac" = lib.hm.dag.entryBefore ["*"] {
          HostName = "192.168.2.111";
          ProxyJump = "pioneer";

          # No User: the BMC account shares the local username.
          IdentityFile = "~/.ssh/id_idrac";
          IdentitiesOnly = true;

          # BMC OpenSSH 6.6 can only sign SHA-1 ssh-rsa.
          PubkeyAcceptedAlgorithms = "+ssh-rsa";
          HostKeyAlgorithms = "+ssh-rsa";

          # Silences only the permanent post-quantum warning; blanket `no` would
          # hide future weak-crypto warnings too.
          WarnWeakCrypto = "no-pq-kex";

          # Two slow handshake hops per command; re-enable multiplexing here
          # (disabled globally).
          ControlMaster = "auto";
          ControlPersist = "10m";
        };
      };
    };

    nixos = {
      imports = [
        inputs.nixos-facter-modules.nixosModules.facter
        {facter.reportPath = ./_facter/voyager.facter.json;}
        (import ./_hw/voyager/framework-12.nix {inherit inputs;})
        inputs.disko.nixosModules.disko
        (import ./_hw/voyager/disko.nix {device = "/dev/nvme0n1";})
        # GitHub API token for nix and tack: unauthenticated, 60 requests/h is less than one pin update.
        # `!include` skips a missing file, so nix still works before sops renders it.
        ({config, ...}: {
          sops.secrets."github/token" = {};
          sops.templates."nix-access-tokens.conf" = {
            content = "access-tokens = github.com=${config.sops.placeholder."github/token"}\n";
            owner = "lvdar";
          };
          nix.extraOptions = "!include ${config.sops.templates."nix-access-tokens.conf".path}";
        })
      ];

      cosmos = {
        hardware.v4l2loopback.devices = [
          {
            number = 1;
            label = "OBS Virtual Camera";
          }
        ];

        cli.programs.nh.flake-dir = "/home/lvdar/nix-config";

        # Deploys build every host's closure here; collect mid-build well before the disk fills.
        system.nix = {
          minFree = 20 * 1024 * 1024 * 1024;
          maxFree = 40 * 1024 * 1024 * 1024;
        };

        programs.taskwarrior.sync.serverUrl = "http://endeavour.nb.lvdar.nl:10222";
      };

      # Deploys leave other hosts' closures dead here; a weekly clean lets them pile up.
      programs.nh.clean.dates = "daily";

      # A laptop joins foreign networks: sshd only over the mesh.
      services.openssh.openFirewall = false;
      cosmos.services.netbird.client.exposedPorts = [2222];

      boot = {
        kernelParams = ["quiet"];
        extraModprobeConfig = ''
          options iwlwifi power_save=0 uapsd_disable=1
          options iwlmvm power_scheme=1

          # NuPhy Air75 registers as an Apple keyboard; fnmode=0 makes its top row plain F1-F12 without Fn.
          options hid_apple fnmode=0
        '';

        plymouth.enable = true;

        loader.timeout = 0;
      };

      # zram (priority 5) fills before the swapfile (-2), which stays the hibernation target.
      zramSwap.enable = true;
      boot.kernel.sysctl."vm.swappiness" = 100;

      # NM owns the uplink, so dhcpcd must not also lease wlp0s20f3. Not via
      # networking.useDHCP: facter sets per-interface useDHCP, which dhcpcd ORs in.
      networking.dhcpcd.enable = false;

      # IPv6-only at home; endeavour translates for what is left (services.nat64). clatd stops by itself
      # wherever there is IPv4. Not NetworkManager's own CLAT: it would use the KPN Box as its gateway.
      cosmos.desktop.wifi.ipv6Only = ["wifi-van-dartel-kpn"];
      services.clatd = {
        enable = true;
        settings.plat-fallback-prefix = nat64Prefix;
      };

      networking.networkmanager.wifi.powersave = false;
      environment.etc."NetworkManager/conf.d/wifi.conf".text = ''
        [connection]
        wifi.powersave = 2

        [device]
        wifi.scan-rand-mac-address = no
      '';
      networking.wireless.extraConfig = ''
        bgscan=""
      '';

      networking.firewall.allowedUDPPorts = [25565];
      networking.firewall.allowedTCPPorts = [25565];

      cosmos.system.impermanence.device = "/dev/mapper/crypted";

      cosmos.system.boot.secureBoot = true;

      # Push the desktop closure and pioneer's toplevel (built on endeavour,
      # copied back here) so CI needn't rebuild them.
      cosmos.services.attic.client.watchStore.enable = true;

      system.stateVersion = "24.11";
    };
  };
}
