# default.nix — the flake's outputs over the tack-resolved pins; flake.nix and .tangled/ci.nix call it.
{
  sourceInfo,
  tackOverrides ? {},
}: let
  pins = removeAttrs (import ./.tack {overrides = tackOverrides;}) ["_meta" "_patched" "__functor"];
  inputs = pins // {inherit self;};
  # Carries rev/dirtyRev for core.revision and the source as outPath, like a flake's own self.
  self = outputs // sourceInfo // {inherit inputs outputs sourceInfo;};
  outputs = pins.flake-parts.lib.mkFlake {inherit inputs;} (pins.import-tree ./modules);
in
  outputs
