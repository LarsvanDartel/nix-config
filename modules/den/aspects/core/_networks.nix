# _networks — the fleet's IPv6 ranges, imported where a host needs one.
{
  inputs ? {},
}: let
  # Without leading zeros: the text equals what DNS returns.
  group = i: domain: builtins.head (builtins.match "0{0,3}(.+)" (builtins.substring i 4 (builtins.hashString "sha256" domain)));
in rec {
  # KPN's prefix for the home LAN, private because this repo is public. Also in the IP filter of the
  # Cloudflare token endeavour and pioneer share: a new prefix means updating that too.
  homePrefix6 = inputs.nix-secrets.home-prefix6;

  # gaia itself. Its /64 is Hetzner's: leaving Hetzner means a new value here, in appPrefix and in edgePrefix.
  gaiaAddress4 = "46.225.18.220";
  gaiaAddress6 = "2a01:4f8:c2c:ec19::1";
  gaiaPrefix6 = "2a01:4f8:c2c:ec19::/64";

  # Public apps on endeavour, through services.edge-tunnel. Each domain's address follows from its name.
  appPrefix = "2a01:4f8:c2c:ec19:a::/80";
  appAddress = domain: "2a01:4f8:c2c:ec19:a:${group 0 domain}:${group 4 domain}:${group 8 domain}";

  # Names that gaia serves itself (services.app-ingress.edge).
  edgePrefix = "2a01:4f8:c2c:ec19:c::/80";
  edgeNameAddress = domain: "2a01:4f8:c2c:ec19:c:${group 0 domain}:${group 4 domain}:${group 8 domain}";

  # Mesh-only apps on endeavour: ours, routed by NetBird and dropped on every interface but wt0.
  meshAppPrefix = "fd5c:9a1e:70:b::/64";
  meshAppAddress = domain: "fd5c:9a1e:70:b:0:${group 0 domain}:${group 4 domain}:${group 8 domain}";

  # Our own ranges, used nowhere but at home: unbound on endeavour at ::53, and NAT64. Unlike
  # 64:ff9b::/96, this NAT64 prefix may carry private IPv4 addresses, such as the switch's.
  homeDnsPrefix = "fd5c:9a1e:70:53::/64";
  nat64Prefix = "64:ff9b:1::/96";
  # What NAT64 clients look like on the IPv4 side.
  nat64Pool4 = "172.31.64.128/25";

  # Pods and Services on endeavour's k3s. The IPv4 ranges are k3s's defaults.
  podPrefix4 = "10.42.0.0/16";
  podPrefix6 = "fd5c:9a1e:70:4200::/56";
  servicePrefix4 = "10.43.0.0/16";
  servicePrefix6 = "fd5c:9a1e:70:4300::/112";
  # kube-dns: k3s gives it the tenth address of each range.
  clusterDns4 = "10.43.0.10";
  clusterDns6 = "fd5c:9a1e:70:4300::a";

  # Our own home network, behind endeavour (services.own-network). Its public prefix is KPN's.
  ownPrefix4 = "192.168.20.0/24";
  ownPrefix6 = "fd5c:9a1e:70:20::/64";
  ownAddress6 = "fd5c:9a1e:70:20::1";

  # Public halves of `wireguard/edge` in each host's sops file.
  edgeKeys = {
    gaia = "Y2frZ+45Zjk01Lm4Tx6PXCEyb/i3uQ/Q/8j5gCG6AQs=";
    endeavour = "OSWIUBJlPTbZbMXtxG0cplkhXf3A+nhmFc6aGMaHsEA=";
  };

  # What NetBird puts on wt0.
  meshPrefix6 = "fd76:eec9:be98:fa33::/64";
}
