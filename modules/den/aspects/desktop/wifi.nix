# desktop.wifi — NetworkManager profiles for the Wi-Fi networks listed in nix-secrets' wifi-networks.
{inputs, ...}: {
  den.aspects.desktop.wifi.nixos = {
    config,
    lib,
    ...
  }: let
    networks = inputs.nix-secrets.wifi-networks;
    sopsKey = name: "keys/wifi/${name}";

    # Where each key-mgmt takes its secret; open and OWE networks have none.
    secretSlots = {
      wpa-psk = {
        setting = "wifi-security";
        key = "psk";
      };
      sae = secretSlots.wpa-psk;
      wpa-eap = {
        setting = "802-1x";
        key = "password";
      };
    };
    slotOf = net: secretSlots.${net.wifi-security.key-mgmt or ""} or null;
    secured = lib.filterAttrs (_: net: slotOf net != null) networks;
  in {
    sops.secrets = lib.mapAttrs' (name: _: lib.nameValuePair (sopsKey name) {}) secured;

    networking.networkmanager.ensureProfiles = {
      profiles = lib.mapAttrs (name: net: let
        slot = slotOf net;
      in
        lib.foldl' lib.recursiveUpdate {
          connection = {
            id = name;
            type = "wifi";
          };
          wifi.mode = "infrastructure";
          ipv4.method = "auto";
          ipv6.method = "auto";
        } [
          net
          # Agent-owned: nm-file-secret-agent passes the file verbatim, so no keyfile escaping.
          (lib.optionalAttrs (slot != null) {${slot.setting}."${slot.key}-flags" = 1;})
        ])
      networks;

      secrets.entries =
        lib.mapAttrsToList (name: net: let
          slot = slotOf net;
        in {
          matchId = name;
          matchSetting = slot.setting;
          inherit (slot) key;
          file = config.sops.secrets.${sopsKey name}.path;
        })
        secured;
    };
  };
}
