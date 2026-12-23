# services.eac-boot — Easy Anti-Cheat Linux v2: the host on CachyOS's signed EAC kernel, booted once through CachyOS's signed systemd-boot.
{inputs, ...}: {
  tack.inputs.nix-cachyos-kernel = {
    url = "github:xddxdd/nix-cachyos-kernel";
    type = "fetch";
    group = "system";
  };

  den.aspects.services.eac-boot.nixos = {
    config,
    lib,
    pkgs,
    extendModules,
    ...
  }: let
    inherit (lib.options) mkOption;
    inherit (lib.types) bool;
    inherit (lib.strings) concatStringsSep;

    cfg = config.cosmos.services.eac-boot;
    esp = config.boot.loader.efi.efiSysMountPoint;
    src = inputs.nix-cachyos-kernel;
    eacPkgs = pkgs.callPackage "${src}/eac" {};
    label = "CachyOS EAC";
    epicDirs = ["/usr/local/bin" "/usr/lib/systemd/system"];

    eac = extendModules {
      modules = [
        "${src}/eac/modules/epic-eac.nix"
        {
          cosmos.services.eac-boot.variant = true;
          services.epic-eac.enable = true;

          # Only modules CachyOS signed at build time load (module.sig_enforce=1): no out-of-tree ones.
          boot.kernelPackages = lib.mkForce eacPkgs.linuxPackages-cachyos-eac;
          boot.extraModulePackages = lib.mkForce [];
          services.xserver.videoDrivers = lib.mkForce ["modesetting"];

          # EAC checks these on the kernel command line.
          security.lsm = lib.mkForce ["landlock" "lockdown" "yama" "integrity" "bpf"];
          boot.kernelParams = ["lockdown=integrity" "iommu.passthrough=0" "intel_iommu=on" "module.sig_enforce=1" "sysctl.kernel.kexec_load_disabled=1"];
          boot.kernel.sysctl."kernel.kexec_load_disabled" = 1;

          # Epic's installer records the product and the authorized users here.
          cosmos.system.impermanence.persist.directories = ["/var/lib/easyanticheat_eos"];

          boot.initrd.systemd.services.eac-hibernation-guard = import ./_hibernation-guard.nix {
            name = "eac";
            units = ["rollback.service" "sysroot.mount"];
          };

          # In the initrd, not through impermanence: systemd reads unit files before stage 2's bind mounts exist.
          fileSystems = lib.genAttrs epicDirs (dir: {
            device = "/persist${dir}";
            fsType = "none";
            options = ["bind"];
            depends = ["/persist"];
            neededForBoot = true;
          });
        }
      ];
    };

    kernel = "${eac.config.boot.kernelPackages.kernel}/${eac.config.system.boot.loader.kernelFile}";
    initrd = "${eac.config.system.build.initialRamdisk}/${eac.config.system.boot.loader.initrdFile}";
    entry = pkgs.writeText "eac.conf" ''
      title EAC (CachyOS kernel)
      linux /EFI/cachyos-eac/vmlinuz
      initrd /EFI/cachyos-eac/initrd
      options init=${eac.config.system.build.toplevel}/init ${concatStringsSep " " eac.config.boot.kernelParams}
    '';
  in {
    options.cosmos.services.eac-boot.variant = mkOption {
      type = bool;
      default = false;
      internal = true;
      description = "Whether this evaluation is the system the EAC entry boots, which installs no entry itself.";
    };

    config = lib.mkIf (!cfg.variant) {
      system.build.eac = eac;

      systemd.tmpfiles.rules =
        map (dir: "d /persist${dir} 0755 root root -") epicDirs
        # A copy, not a symlink: sbctl enroll-keys --custom skips anything but regular files.
        ++ ["C+ /var/lib/sbctl/keys/custom/db/cachyos-eac-ca.der - - - - ${eacPkgs.cachyos-eac-signing-key}/cachyos-eac-ca.der"];

      # lzbt garbage-collects only EFI/nixos and nixos-* in EFI/Linux, so these files stay.
      # Never sign them with sbctl: EAC accepts only CachyOS's signature.
      systemd.services.eac-boot-entry = {
        description = "Install the EAC boot entry and CachyOS's signed systemd-boot on the ESP";
        wantedBy = ["multi-user.target"];
        unitConfig.RequiresMountsFor = [esp];
        path = [pkgs.efibootmgr pkgs.util-linux pkgs.diffutils];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          dir=${esp}/EFI/cachyos-eac
          mkdir -p "$dir" ${esp}/loader/entries
          put() {
            if ! cmp -s "$1" "$2"; then
              cp "$1" "$2.tmp"
              mv "$2.tmp" "$2"
            fi
          }
          put ${eacPkgs.systemd-boot-cachyos-signed}/systemd-bootx64.efi "$dir/systemd-bootx64.efi"
          put ${kernel} "$dir/vmlinuz"
          put ${initrd} "$dir/initrd"
          put ${entry} ${esp}/loader/entries/eac.conf

          # --create-only: the entry must not go to the front of BootOrder.
          if ! efibootmgr | grep -q '^Boot[0-9A-F]\{4\}\* ${label}'; then
            dev=$(findmnt -no SOURCE ${esp})
            efibootmgr --create-only --disk "/dev/$(lsblk -no PKNAME "$dev")" \
              --part "$(cat "/sys/class/block/$(basename "$dev")/partition")" \
              --label '${label}' --loader '\EFI\cachyos-eac\systemd-bootx64.efi'
          fi
        '';
      };

      environment.systemPackages = [
        (pkgs.writeShellApplication {
          name = "eac";
          runtimeInputs = [pkgs.efibootmgr pkgs.gnused pkgs.gnugrep];
          text = ''
            if [ "$(id -u)" -ne 0 ]; then
              exec sudo "$0" "$@"
            fi
            if ! grep -qa 'CachyOS EAC CA' /sys/firmware/efi/efivars/db-d719b2cb-3d3a-4596-a3bc-dad00e67656f; then
              echo "eac: the CachyOS EAC CA is not in db; enroll it first (docs/src/hosts.md)" >&2
              exit 1
            fi
            num=$(efibootmgr | sed -n 's/^Boot\([0-9A-F]\{4\}\)\* ${label}.*/\1/p')
            if [ -z "$num" ]; then
              echo "eac: no '${label}' firmware entry; run systemctl restart eac-boot-entry" >&2
              exit 1
            fi
            # Both systemd-boots read LoaderEntryOneShot; BootNext picks the CachyOS-signed one.
            ${lib.getExe' config.systemd.package "bootctl"} set-oneshot eac.conf
            efibootmgr --bootnext "$num" >/dev/null
            systemctl reboot
          '';
        })
      ];
    };
  };
}
