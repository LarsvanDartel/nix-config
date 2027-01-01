# desktop.wifi — NetworkManager profiles for the Wi-Fi networks listed in nix-secrets' wifi-networks.
{inputs, ...}: {
  den.aspects.desktop.wifi.nixos = {
    config,
    lib,
    ...
  }: let
    cfg = config.cosmos.desktop.wifi;
    networks = inputs.nix-secrets.wifi-networks;
    # The attr name is the sops key and keyfile name, so kebab-case; nmcli shows the SSID.
    sopsKey = name: "wifi/${name}";
    idOf = net: net.connection.id or net.wifi.ssid;

    # Where each key-mgmt takes its secret; open and OWE networks have none.
    # `group` is the keyfile alias, `setting` the D-Bus name the agent is asked for.
    secretSlots = {
      wpa-psk = {
        group = "wifi-security";
        setting = "802-11-wireless-security";
        key = "psk";
      };
      sae = secretSlots.wpa-psk;
      wpa-eap = {
        group = "802-1x";
        setting = "802-1x";
        key = "password";
      };
    };
    slotOf = net: secretSlots.${net.wifi-security.key-mgmt or ""} or null;
    secured = lib.filterAttrs (_: net: slotOf net != null);

    # Every profile, with the network whose secret it uses: an IPv6-only one has a second, the way back.
    profiles =
      lib.mapAttrs (secret: net: {inherit secret net;}) networks
      // lib.listToAttrs (map (name: let
          net = networks.${name};
        in
          lib.nameValuePair "${name}-dual-stack" {
            secret = name;
            net = lib.recursiveUpdate net {
              connection = {
                id = "${idOf net} (dual-stack)";
                autoconnect = false;
              };
            };
          })
        cfg.ipv6Only);
  in {
    options.cosmos.desktop.wifi.ipv6Only = lib.mkOption {
      type = lib.types.listOf (lib.types.enum (lib.attrNames networks));
      default = [];
      description = ''
        Networks (nix-secrets names) to use without IPv4; IPv4-only sites need
        a CLAT and a NAT64 there. Each also gets a "(dual-stack)" profile, to
        pick by hand when that fails.
      '';
    };

    config = {
      sops.secrets = lib.mapAttrs' (name: _: lib.nameValuePair (sopsKey name) {}) (secured networks);

      networking.networkmanager.ensureProfiles = {
        profiles =
          lib.mapAttrs (name: {net, ...}: let
            slot = slotOf net;
          in
            lib.foldl' lib.recursiveUpdate {
              connection = {
                id = idOf net;
                type = "wifi";
              };
              wifi.mode = "infrastructure";
              ipv4.method =
                if lib.elem name cfg.ipv6Only
                then "disabled"
                else "auto";
              ipv6.method = "auto";
            } [
              net
              # Agent-owned: nm-file-secret-agent passes the file verbatim, so no keyfile escaping.
              (lib.optionalAttrs (slot != null) {${slot.group}."${slot.key}-flags" = 1;})
            ])
          profiles;

        secrets.entries =
          lib.mapAttrsToList (_: {
            net,
            secret,
          }: let
            slot = slotOf net;
          in {
            matchId = idOf net;
            matchSetting = slot.setting;
            inherit (slot) key;
            file = config.sops.secrets.${sopsKey secret}.path;
          })
          (lib.filterAttrs (_: p: slotOf p.net != null) profiles);
      };
    };
  };
}
