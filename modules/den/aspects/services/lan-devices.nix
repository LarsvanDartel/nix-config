# services.lan-devices — names for our devices on the home LAN: `<name>.lan.lvdar.nl` from the fleet's resolvers, plain `<name>` on the including host.
{lib, ...}: let
  # Hand-synced with the reservations in the KPN Box; see docs/src/networking.md#the-home-lan.
  devices = {
    telstar = "192.168.2.103";
    switch = "192.168.2.110";
    idrac = "192.168.2.111";
    mr5u = "192.168.2.112";
  };
  fqdn = name: "${name}.lan.lvdar.nl";
in {
  den.aspects.services.lan-devices = {
    mesh-dns-record = lib.mapAttrs' (name: address: lib.nameValuePair (fqdn name) [address]) devices;

    # Not a search domain: every mistyped short name would resolve to the public *.lvdar.nl wildcard.
    nixos.networking.hosts = lib.mapAttrs' (name: address: lib.nameValuePair address [(fqdn name) name]) devices;
  };
}
