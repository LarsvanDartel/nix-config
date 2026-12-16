# desktop.wifi — NetworkManager profiles for the Wi-Fi networks listed in nix-secrets' wifi-networks.
{inputs, ...}: {
  den.aspects.desktop.wifi.nixos = {
    config,
    lib,
    ...
  }: let
    networks = inputs.nix-secrets.wifi-networks;
    # The attr name is the sops key and keyfile name, so kebab-case; nmcli shows the SSID.
    sopsKey = name: "keys/wifi/${name}";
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
    secured = lib.filterAttrs (_: net: slotOf net != null) networks;
  in {
    sops.secrets = lib.mapAttrs' (name: _: lib.nameValuePair (sopsKey name) {}) secured;

    networking.networkmanager.ensureProfiles = {
      profiles =
        lib.mapAttrs (_: net: let
          slot = slotOf net;
        in
          lib.foldl' lib.recursiveUpdate {
            connection = {
              id = idOf net;
              type = "wifi";
            };
            wifi.mode = "infrastructure";
            ipv4.method = "auto";
            ipv6.method = "auto";
          } [
            net
            # Agent-owned: nm-file-secret-agent passes the file verbatim, so no keyfile escaping.
            (lib.optionalAttrs (slot != null) {${slot.group}."${slot.key}-flags" = 1;})
          ])
        networks;

      secrets.entries =
        lib.mapAttrsToList (name: net: let
          slot = slotOf net;
        in {
          matchId = idOf net;
          matchSetting = slot.setting;
          inherit (slot) key;
          file = config.sops.secrets.${sopsKey name}.path;
        })
        secured;
    };
  };
}
