# _networks — the fleet's IPv6 ranges, imported where a host needs one.
{
  inputs,
  lib ? inputs.nixpkgs.lib,
}: let
  # Through an integer, which drops leading zeros: the text equals what DNS returns.
  group = i: domain: lib.toLower (lib.toHexString (lib.fromHexString (builtins.substring i 4 (builtins.hashString "sha256" domain))));
in rec {
  # KPN's prefix for the home LAN, private because this repo is public. Also in the IP filter of the
  # Cloudflare token endeavour and pioneer share: a new prefix means updating that too.
  homePrefix6 = inputs.nix-secrets.home-prefix6;

  # gaia itself. Its /64 is Hetzner's: leaving Hetzner means a new value here and in appPrefix.
  gaiaAddress6 = "2a01:4f8:c2c:ec19::1";

  # Public apps on endeavour, through services.edge-tunnel. Each domain's address follows from its name.
  appPrefix = "2a01:4f8:c2c:ec19:a::/80";
  appAddress = domain: "2a01:4f8:c2c:ec19:a:${group 0 domain}:${group 4 domain}:${group 8 domain}";

  # Public halves of `wireguard/edge` in each host's sops file.
  edgeKeys = {
    gaia = "Y2frZ+45Zjk01Lm4Tx6PXCEyb/i3uQ/Q/8j5gCG6AQs=";
    endeavour = "OSWIUBJlPTbZbMXtxG0cplkhXf3A+nhmFc6aGMaHsEA=";
  };

  # What NetBird puts on wt0.
  meshPrefix6 = "fd76:eec9:be98:fa33::/64";
}
