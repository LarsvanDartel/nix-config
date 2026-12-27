# services.stalwart

Source: `modules/den/aspects/services/stalwart.nix`.

## The kanidm directory and boot order

Stalwart fetches its OIDC directory's discovery document (`https://auth.lvdar.nl/.well-known/oauth-authorization-server/oauth2/openid/stalwart`) exactly once, when the server process starts. If that fetch fails, the directory object is marked unavailable for the process lifetime — `Store not configured` on every IMAP/JMAP session, no retry, and `stalwart-provision` cannot fix it because provisioning only writes objects, it does not re-run directory initialization.

This bit for real on 2026-12-11: gaia and endeavour both rebooted a few minutes apart, gaia's stalwart started while kanidm on endeavour was not answering yet, and mail stayed broken all day until stalwart was restarted by hand.

`stalwart.service` therefore has a `preStart` that polls the discovery URL until kanidm answers (`curl -f` — a 502 from gaia's nginx while the mesh is down also fails, so a mere HTTP response is not enough), for up to five minutes. If kanidm is still down after that, stalwart starts anyway and fails the same way it always did; hard outages need a manual `systemctl restart stalwart` once kanidm is back.

## The pinned key type

`security.acme.certs."mail.lvdar.nl".keyType` repeats nixpkgs' current default on purpose. NixOS names lego's state directory after a hash of the certificate's settings, the key type among them, and `--reuse-key` only reuses a key it finds in that directory.

On 2026-12-17 a pins update brought in nixpkgs' new default, `ec384` instead of `ec256`. Lego started over in an empty directory with a new key, while the TLSA record kept the old hash. Senders that check DANE held back their mail until the record was corrected on 2026-12-27; senders that don't check it, such as Amazon, were unaffected.

`services.mail-tlsa` now catches any mismatch, whatever the cause. It reads the key from port 25 rather than from disk, because stalwart keeps serving the old one until it restarts.

A `lib.warnIf` on the pin fails the build when the default moves away from `ec384`. Nothing is broken at that point. Either keep the pin and set the value the guard compares with to the new default, or change both and replace the key as below.

## Replacing the key

Lego creates the new key during the deploy, so its hash can't be published in advance. Without a TLSA record, senders fall back to ordinary TLS and mail keeps flowing, so take the record away first:

1. Delete the `_25._tcp.mail` TLSA record in Cloudflare and wait an hour, its TTL. `MailTlsaMismatch` fires until the last step.
2. Deploy gaia, and check that stalwart restarted with the new certificate.
3. Run `systemctl start mail-tlsa` on gaia and publish the `served` hash from `journalctl -u mail-tlsa` as `3 1 1 <hash>`.
4. Run it again once the record resolves; it should log `match=1`.
