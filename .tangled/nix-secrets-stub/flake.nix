# nix-secrets-stub — keyless CI stand-in for the private nix-secrets input; see docs/src/secrets.md#plaintext-values.
{
  description = "Empty stand-in for nix-secrets, for credential-free CI";
  outputs = _: {
    # Turns off validateSopsFiles: the stub has no sops files.
    stub = true;
    gewis-aliases = ["alias@example.org"];
    home-prefix6 = "2001:db8::/48";
    dot-name = "dns-example";
    gewis-address-books.example = "https://dav.example.org/Contacts/example/";
    # Named like the real one: hosts/voyager.nix refers to it.
    wifi-networks.wifi-van-dartel-kpn = {
      wifi.ssid = "example";
      wifi-security.key-mgmt = "wpa-psk";
    };
  };
}
