# desktop.luciole — the Luciole file manager as the FileChooser portal, with GVfs; its home half goes to every user.
{
  den,
  inputs,
  ...
}: {
  flake-file.inputs.luciole = {
    url = "github:noctalia-dev/luciole";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  den.aspects.desktop.luciole = {
    provides.to-users.includes = [den.aspects.home.luciole];

    nixos = {
      lib,
      pkgs,
      ...
    }: {
      # Trash and sftp/smb/WebDAV locations; the package only carries the client modules.
      services.gvfs.enable = true;

      # Also registers its FileManager1 D-Bus service. Umbriel's portal config already prefers it.
      xdg.portal.extraPortals = [inputs.luciole.packages.${pkgs.stdenv.hostPlatform.system}.default];
      xdg.portal.config.niri."org.freedesktop.impl.portal.FileChooser" = lib.mkForce ["luciole" "gtk"];
    };
  };
}
