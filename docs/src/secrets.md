# Secrets

Secrets are sops-nix, sourced from the private `nix-secrets` pin over SSH (`git+ssh`). **The flake cannot be evaluated without access to that repo.** Machines without a key (CI) build through `.tangled/ci.nix`, which overrides the pin with `.tangled/nix-secrets-stub` ([Pins](pins.md#keyless-builds); sound because `validateSopsFiles = false`).

## Adding a secret

From the `~/nix-secrets` clone, which has the age key:

```bash
nix run nixpkgs#sops -- set hosts/<host>/secrets.yaml '["keys"]["<service>"]["<name>"]' '"value"'
```

Keys are kebab-case paths nested under `keys`; each host's file is encrypted to that host's age key + the user key (`hosts/common` to all hosts). There is no `delete` subcommand; use `sops unset <file> '<path>'`. Then commit, push, and **update the pin** in nix-config (`nix run .#write-tack -- nix-secrets`): hosts read secrets through the pin, so an un-pushed or un-pinned change is invisible. The consuming aspect must declare the key in `sops.secrets`; a missing key fails `sops-install-secrets` at activation for *every* secret on that host, so land the secret before the config that references it.

## Plaintext values

Values that aren't secret but should stay out of this public repo, such as the GEWIS send-as addresses (`gewis-aliases`) and global address books (`gewis-address-books`), both read by `home.thunderbird`,, are plain outputs of the nix-secrets flake. nix-config reads them at eval time as `inputs.nix-secrets.<name>`, so they end up in the world-readable store. Any new output must also be added to `.tangled/nix-secrets-stub/flake.nix` with an example value, or keyless builds fail to evaluate. Then pin it the same way as a sops secret.

### Wi-Fi networks

`desktop.wifi` (voyager) turns the `wifi-networks` output into declarative NetworkManager profiles. Each entry's attr name is kebab-case: it names the sops key and the keyfile. The entry holds keyfile settings (`wifi.ssid`, `wifi-security.key-mgmt`, `802-1x.*`, ...), and `connection.id` defaults to the SSID. The secret is `keys/wifi/<name>` in `hosts/voyager/secrets.yaml`: the PSK for `wpa-psk`/`sae`, the password for `wpa-eap`; open networks have none. nm-file-secret-agent hands the secret to NetworkManager verbatim, so store it raw, without keyfile escaping. Add the secret before the entry, then pin as above. Networks joined by hand still live in the persisted `/etc/NetworkManager`; delete a hand-saved copy once its entry is deployed, or it shows up twice.

## Where keys live

|key|where|decrypted / used by|
|---|---|---|
|host SSH keys (ed25519)|`/persist/etc/ssh/ssh_host_ed25519_key` (`/etc/ssh` on pioneer)|the host itself: pinned fleet-wide via the `sshHostKey` fact, and voyager's remote-build identity. Not a sops identity: SSH keys cannot be post-quantum age recipients|
|host age keys (ML-KEM-768 + X25519)|`/persist/etc/sops-nix/key.txt` (`/etc/sops-nix` on pioneer), `sops.age.keyFile`|the host's sops identity (`&<host>`). Generated on the host with `age-keygen -pq`; restic backs it up with `/persist/etc` on endeavour and gaia|
|user age keys (ML-KEM-768 + X25519)|`~/.config/sops/age/keys.txt`, a symlink to `/run/secrets/keys/age` (`keys/age` in each host's file): `&lvdar` on voyager, `&nixos` on the servers|`&lvdar` is a recipient of every file, `&nixos` of `users/common`; home-manager's sops decrypts with them|
|`keys/ssh/voyager` (device key), `keys/ssh/idrac`|`hosts/voyager/secrets.yaml`|voyager only, placed by `home.ssh` into `~/.ssh/id_voyager`, `~/.ssh/id_idrac`. Public halves in `modules/den/aspects/core/_ssh-keys/`|
|`keys/opencloud/app-token`|`hosts/voyager/secrets.yaml`|voyager's `home.opencloud`: the rclone WebDAV password for the `~/OpenCloud` mount. An OpenCloud App Token (cloud.lvdar.nl → account settings → App Tokens), since WebDAV cannot do the kanidm login. It expires on the date chosen at creation; rotate by minting a new one, `sops set` it, pin nix-secrets, switch, then delete the old one|
|`keys/knot/env` (`KNOT_MASTER_KEY`), `keys/knot/repo-signing-keys`|`hosts/endeavour/secrets.yaml`|knot2: the master key unseals `/tank/knot/sealed-keys` (both are needed to restore the knot); the archive is the old knot's per-repo did:plc rotation keys, re-sealed at every start|
|knot2's SSH host key|`/tank/knot/ssh_host_key` (snapshotted, restic)|presented for `git@knot.lvdar.nl`; its public half is pinned in core.ssh|
|`keys/spindle/key`|`hosts/endeavour/secrets.yaml`|the P-256 key behind the spindle's did:web document|
|`keys/kanidm/mail-sender-token`|`hosts/endeavour/secrets.yaml`|`kanidm-mail-sender` (services/kanidm.nix), which drains kanidm's mail queue. Read-write API token of the hand-made `mail-sender` service account (member of `idm_message_senders` only); provisioning cannot create either. Rotate with `kanidm service-account api-token generate mail-sender <label> --readwrite`|
|`keys/netbird/api-token`|`hosts/gaia/secrets.yaml`|netbird-services (publishing) and netbird-token-expiry on gaia. A personal access token of the `lvdar` owner account, so the one exception to the rule below. Expires after at most 365 days; netbird-token-expiry alerts 21 days before. Rotate by minting a new one with the old (`POST /api/users/<id>/tokens`, `{"name": …, "expires_in": 365}` on `127.0.0.1:8011/api` on gaia), `sops set` it, pin nix-secrets, deploy, then delete the old token|
|YubiKey FIDO2 resident keys|on the YubiKeys (`ssh-keygen -K` recovers the handles)|break-glass root access ([SSH](networking.md#ssh))|

Servers hold no user identity: nothing on endeavour, gaia or pioneer can log in anywhere as lvdar. The one exception is Stalwart's recovery admin on gaia (`keys/stalwart/admin`), which can impersonate any mail account (`<account>%admin`); `services.holiday-calendar` and `services.birthday-calendar` use that to write their calendars (and the latter to read the contacts).

## Post-quantum recipients

Every recipient in `.sops.yaml` is a hybrid post-quantum age key (`age1pq1…`, from `age-keygen -pq`). Never add an X25519 (`age1…`) or SSH recipient: a copy of the repo is all a future quantum attacker needs to open its stanza. After any recipient change run `sops updatekeys -y` and then `sops rotate -i` on each affected file. updatekeys only re-wraps the existing data key, which history still holds wrapped to the old recipients.

## Rotating an SSH key

For a device key (`id_<host>`) or the iDRAC key.

1. Generate it outside the repo: `ssh-keygen -t ed25519 -N "" -C lars@lvdar.nl -f /tmp/rot/id_<name>` (the iDRAC key is `-t rsa -b 2048`: its OpenSSH 6.6 cannot parse ed25519 and rejects 4096-bit keys).
2. In `~/nix-secrets`: `nix run nixpkgs#sops -- set hosts/<host>/secrets.yaml '["keys"]["ssh"]["<name>"]' "$(jq -Rs . < /tmp/rot/id_<name>)"`; commit and push.
3. In nix-config: copy the `.pub` to `modules/den/aspects/core/_ssh-keys/id_<name>.pub`, run `nix run .#write-tack -- nix-secrets`, and for the device key add the old public key to `allowed_signers` in `home/cli/git.nix` so old commits stay verifiable. Commit, push.
4. Register the new public key where the old one is authorized (GitHub and tangled for the device key, the iDRAC user's SSH keys); keep the old one until the switch is done.
5. Roll out so the workstation never loses access: `deploy .` (every server, pioneer included) while voyager still holds the old key (servers now authorize the new one), then `nh os switch` on voyager. If anything locks out, use the YubiKey break-glass.
6. Remove the old public key everywhere, then `shred -u /tmp/rot/*`.
