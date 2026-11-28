# inputs — core infrastructure pins; feature pins are declared in their own modules.
{lib, ...}: {
  tack.inputs =
    lib.mapAttrs (_: url: {
      inherit url;
      group = "system";
    }) {
      nixpkgs = "github:nixos/nixpkgs/nixos-unstable";
      nixpkgs-stable = "github:NixOS/nixpkgs/nixos-25.11";
      nixpkgs-unstable = "github:NixOS/nixpkgs/nixpkgs-unstable";
      home-manager = "github:nix-community/home-manager";
      nur = "github:nix-community/NUR";
      disko = "github:nix-community/disko";
      nixos-hardware = "github:nixos/nixos-hardware";
      nixos-facter-modules = "github:nix-community/nixos-facter-modules";
    }
    // lib.mapAttrs (_: url: {
      inherit url;
      group = "infra";
    }) {
      flake-parts = "github:hercules-ci/flake-parts";
      import-tree = "github:vic/import-tree";
    };
}
