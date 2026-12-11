# services.stalwart

Source: `modules/den/aspects/services/stalwart.nix`.

## The kanidm directory and boot order

Stalwart fetches its OIDC directory's discovery document (`https://auth.lvdar.nl/.well-known/oauth-authorization-server/oauth2/openid/stalwart`) exactly once, when the server process starts. If that fetch fails, the directory object is marked unavailable for the process lifetime — `Store not configured` on every IMAP/JMAP session, no retry, and `stalwart-provision` cannot fix it because provisioning only writes objects, it does not re-run directory initialization.

This bit for real on 2026-12-11: gaia and endeavour both rebooted a few minutes apart, gaia's stalwart started while kanidm on endeavour was not answering yet, and mail stayed broken all day until stalwart was restarted by hand.

`stalwart.service` therefore has a `preStart` that polls the discovery URL until kanidm answers (`curl -f` — a 502 from gaia's nginx while the mesh is down also fails, so a mere HTTP response is not enough), for up to five minutes. If kanidm is still down after that, stalwart starts anyway and fails the same way it always did; hard outages need a manual `systemctl restart stalwart` once kanidm is back.
