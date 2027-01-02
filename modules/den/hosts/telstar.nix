# telstar — Raspberry Pi 400 (aarch64): the bedroom's music player, dashboard and desktop, unlocked and so without fleet credentials.
{
  den,
  inputs,
  ...
}: let
  # Hand-synced with `rest_command.telstar_sleep` in k8s/home-assistant.nix.
  sleepPort = 8929;
in {
  den.hosts.aarch64-linux.telstar = {
    users.media = {};
    deploy = true;
    deployByDefault = false;
    # Not in the mesh: the setup key is in hosts/common, which this host cannot decrypt.
    deployAddress = "telstar.lan.lvdar.nl";
    sshHostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBH5uti1I5ha+tp6OQYwPmc4GKw+wb4IU3Sk0xmYgX5N";

    # Identities and tools for the fleet; home.displays only places voyager's monitors.
    excludes = with den.aspects; [
      core.yubikey
      home.displays
      home.git
      home.lazygit
      home.nvim
      home.ssh
    ];
  };

  den.aspects.telstar = {
    includes = with den.aspects; [
      desktop.audio
      desktop.bluetooth
      desktop.fontconfig
      desktop.styling
      desktop.umbriel
      services.sendspin
    ];

    provides.media = {
      includes = with den.aspects.home; [
        dashboard
        foot
        mpv
        wallpapers
        zen
      ];

      homeManager = {
        lib,
        pkgs,
        ...
      }: {
        # Without a password: nobody types one at login, so any other keyring asks for it at every start.
        home.activation.keyring = let
          keyring = pkgs.writeText "default-keyring" ''
            [keyring]
            display-name=Default keyring
            ctime=0
            mtime=0
            lock-on-idle=false
            lock-after=false
          '';
        in
          lib.hm.dag.entryAfter ["writeBoundary"] ''
            dir=$HOME/.local/share/keyrings
            if [[ ! -e $dir/default ]]; then
              run install -d -m 700 "$dir"
              run install -m 600 ${keyring} "$dir/Default_keyring.keyring"
              run install -m 600 ${pkgs.writeText "default-keyring-name" "Default_keyring"} "$dir/default"
            fi
          '';
        cosmos.desktops = {
          dashboard = {
            url = "http://192.168.2.104:8123/telstar-screen/main?kiosk";
            inherit sleepPort;
          };
          # Nothing to call on a wall screen, and their tools compile for ARM.
          noctalia.plugins.enable = false;
          # The Pi's GPU redraws the whole screen for it.
          umbriel.settings.appearance.blur.enabled = lib.mkForce false;
          # The display engine cannot map Chromium's buffers: old frames come back and the kernel logs "swiotlb buffer is full".
          umbriel.settings.output.HDMI-A-1.direct_scanout = false;
        };

        # No battery, Wi-Fi, mesh or phone here.
        programs.noctalia.settings.bar.default.end = lib.mkForce [
          "volume"
          "bluetooth"
          "tray"
          "notifications"
          "control-center"
        ];
      };
    };

    nixos = {
      config,
      pkgs,
      ...
    }: let
      session = "${config.programs.umbriel.package}/bin/start-umbriel";
    in {
      imports = [inputs.nixos-hardware.nixosModules.raspberry-pi-4];

      cosmos = {
        services.sendspin.speaker = "B8:D5:0B:69:66:77";
        security.apparmor.coverage = "daemons";
        # No greeter: a session that ends starts again.
        profiles.desktop.addons.greetd.command = session;
      };
      services.greetd.settings.initial_session = {
        command = session;
        user = config.cosmos.user.name;
      };

      boot = {
        # The SSD's adapter: usb-storage leaves it to uas, so without this the root disk never appears.
        initrd.availableKernelModules = ["uas"];
        # The vendor kernel is not in the binary cache.
        kernelPackages = pkgs.linuxPackages;
        # U-Boot takes the kernel's own device tree, which mainline's display and Bluetooth drivers expect.
        loader.generic-extlinux-compatible.useGenerationDeviceTree = true;
        kernelParams = [
          "console=tty0"
          "cma=256M"
          # Keeps the output connected while the KVM shows the laptop.
          "video=HDMI-A-1:1920x1080@60D"
        ];
      };
      hardware.raspberry-pi.firmware.uboot.enable = true;
      hardware.graphics.enable = true;

      # Home Assistant's pod switches the screen off in sleep mode; the port does nothing else.
      networking.firewall.extraCommands = ''
        iptables -A nixos-fw -p tcp -s 192.168.2.104 --dport ${toString sleepPort} -j nixos-fw-accept
      '';

      zramSwap.enable = true;

      # Partitioned by the telstar-image package.
      fileSystems = {
        "/" = {
          device = "/dev/disk/by-label/NIXOS_SD";
          fsType = "ext4";
        };
        "/boot/firmware" = {
          device = "/dev/disk/by-label/FIRMWARE";
          fsType = "vfat";
          options = ["nofail" "noauto"];
        };
      };

      system.stateVersion = "27.05";
    };
  };
}
