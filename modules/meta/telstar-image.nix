# telstar-image — telstar's system as a disk image, for its first boot (`nix build .#telstar-image`).
{
  config,
  inputs,
  lib,
  ...
}: {
  perSystem = {system, ...}: {
    packages = lib.optionalAttrs (system == "x86_64-linux") {
      telstar-image =
        (config.flake.nixosConfigurations.telstar.extendModules {
          modules = [
            "${inputs.nixpkgs}/nixos/modules/installer/sd-card/sd-image.nix"
            ({config, ...}: {
              # As in the installed system: a difference makes the first deploy reload the unmounted unit, and fail.
              fileSystems."/boot/firmware".options = lib.mkForce ["nofail" "noauto"];
              sdImage = {
                # The vendor's overlays and U-Boot barely fit the default 30 MiB.
                firmwareSize = 128;
                populateRootCommands = ''
                  mkdir -p ./files/boot
                  ${config.boot.loader.generic-extlinux-compatible.populateCmd} -c ${config.system.build.toplevel} -d ./files/boot
                '';
              };
            })
          ];
        }).config.system.build.sdImage;
    };
  };
}
