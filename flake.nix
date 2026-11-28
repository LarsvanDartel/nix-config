# flake.nix — entry point; inputs are tack pins (.tack/), wired in default.nix.
{
  description = "lvdar's NixOS config";

  nixConfig.abort-on-warn = true;

  outputs = {self}: import ./. {inherit (self) sourceInfo;};
}
