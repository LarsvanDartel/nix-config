# _networks — the fleet's IPv6 ranges, imported where a host needs one.
{inputs}: {
  # KPN's prefix for the home LAN, private because this repo is public. Also in the IP filter of the
  # Cloudflare token endeavour and pioneer share: a new prefix means updating that too.
  homePrefix6 = inputs.nix-secrets.home-prefix6;

  # What NetBird puts on wt0.
  meshPrefix6 = "fd76:eec9:be98:fa33::/64";
}
