# topology — nix-topology diagrams of the fleet: `nix build .#topology.x86_64-linux.config.output`.
{
  inputs,
  config,
  lib,
  ...
}: let
  hosts = lib.mergeAttrsList (lib.attrValues config.den.hosts);
  meshHosts = lib.filterAttrs (_: host: host.meshAddress != null) hosts;
  nixos = name: config.flake.nixosConfigurations.${name}.config;
  meshInterface = name: (nixos name).services.netbird.clients.default.interface;
  edge = nixos "gaia";
  inherit (import ../den/aspects/core/_networks.nix {inherit inputs;}) meshPrefix6;
  smbios = name: (nixos name).facter.report.smbios.system or {};
in {
  tack.inputs.nix-topology = {
    url = "github:oddlama/nix-topology";
    group = "infra";
  };

  imports = [inputs.nix-topology.flakeModule];

  perSystem.topology.modules = [
    ({config, ...}: let
      inherit (config.lib.topology) mkConnection mkDevice mkInternet mkSwitch;
    in {
      networks.netbird = {
        name = "NetBird mesh";
        cidrv4 = edge.cosmos.services.unbound.mesh.range;
        cidrv6 = meshPrefix6;
      };

      nodes = lib.mkMerge [
        {
          internet = mkInternet {
            connections = mkConnection "gaia" edge.networking.nat.externalInterface;
          };

          netbird = mkSwitch "NetBird mesh" {
            info = "${edge.cosmos.services.netbird.dnsDomain}, control plane on gaia";
            interfaceGroups = [(lib.attrNames meshHosts)];
            connections = lib.mapAttrs (name: _: mkConnection name (meshInterface name)) meshHosts;
          };

          idrac = mkDevice "iDRAC" {
            info = "endeavour's BMC, published by pioneer";
            interfaces.lan.addresses = [(nixos "pioneer").cosmos.services.idrac.address];
            connections.usb = mkConnection "endeavour" "idrac";
          };

          gaia.deviceIcon = "devices.cloud-server";
          voyager.deviceIcon = "devices.laptop";
          pioneer.hardware.info = "Raspberry Pi 3";
          telstar.hardware.info = "Raspberry Pi 400";
        }

        (lib.mapAttrs (name: host: {
            hardware.info = lib.mkIf ((smbios name) ? product) "${(smbios name).manufacturer} ${(smbios name).product}";
            interfaces = lib.optionalAttrs (host.meshAddress != null) {
              ${meshInterface name} = {
                network = "netbird";
                virtual = true;
                type = "wireguard";
                addresses = [host.meshAddress6 host.meshAddress];
              };
            };
          })
          hosts)
      ];
    })
  ];
}
