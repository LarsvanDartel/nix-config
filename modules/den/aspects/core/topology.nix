# core.topology — nix-topology's NixOS module, so the host appears in `.#topology` (modules/meta/topology.nix).
{inputs, ...}: {
  den.aspects.core.topology.nixos.imports = [inputs.nix-topology.nixosModules.default];
}
