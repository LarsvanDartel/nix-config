# core.home-manager — shared home-manager NixOS-module config.
{inputs, ...}: {
  den.aspects.core.home-manager.nixos = {...}: {
    home-manager = {
      useGlobalPkgs = true;
      # Packages land in the system closure, so activation builds nothing: a remote-only
      # builder client (max-jobs = 0) can't build HM's nix-env profile mid-switch.
      useUserPackages = true;
      backupFileExtension = "bak";
      extraSpecialArgs = {inherit inputs;};
      sharedModules = [
        ({osConfig, ...}: {home.stateVersion = osConfig.system.stateVersion;})
      ];
    };
  };
}
