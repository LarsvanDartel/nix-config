# services.netbird-gewis

Source: `modules/den/aspects/services/netbird-gewis.nix`.

## Two agents on one host

The GEWIS client runs next to the fleet agent on `wt0`. NetBird hardcodes some host-wide state, and each environment variable on the GEWIS client moves one piece of it out of `wt0`'s way:

- **`NB_NFTABLES_TABLE`**: every agent deletes the `netbird` nftables table when it starts. Sharing the table, the two agents wipe each other's ACLs, and the fleet's ACL watchdog then restarts `wt0` into the conflict.
- **`NB_USE_LEGACY_ROUTING`**: every agent flushes routing table 7120 and its ip rules when it starts, which drops `wt0`'s routes (endeavour's LAN). Legacy routing puts the GEWIS routes in `main` instead, which `wt0`'s `lookup main suppress_prefixlength 0` rule reads first.
- **`NB_FWMARK_BASE`**: a separate fwmark range, so neither agent's mark matches act on the other's packets.

These variables were checked against NetBird 0.80.0. Re-check them after a NetBird upgrade that changes firewall or routing code.

## TU/e networks only

`nb.gewis.nl` only answers TU/e source addresses, so off campus the agent retries the management connection forever and logs an error every few seconds. The agent therefore does not start at boot. A NetworkManager dispatcher script runs on every network event, asks the kernel how it would route to `nb.gewis.nl` (131.155.74.68), and starts the agent when the route leaves through eduVPN or from a TU/e (131.155.0.0/16) address. Otherwise it stops the agent. The address is the probe target only: any 131.155.0.0/16 address routes the same way.

- The interface name `eduVPN` comes from the NetworkManager profile eduvpn-client creates. If eduvpn-client renames it, the gate stops matching the VPN.
- GEWIS routes only single 10.82.x.x hosts over its mesh. A route to 131.155.0.0/16 through `nb-gewis` would leave through neither eduVPN nor a TU/e address, so the gate would stop the agent on campus.
- An expired peer login (`PermissionDenied … peer login has expired`) is not a network problem: run `netbird-gewis up` on a TU/e network to sign in again.

## GEWIS names only

GEWIS's management marks its nameserver group primary, so the agent gives `nb-gewis` the routing domain `~.` and makes it resolved's default route. That ties with the global `~.` of `services.fleet-dns`, and on a tie resolved asks both scopes and takes the first answer, so public names went to GEWIS's resolvers, which forward to TU/e's anyway. NetBird has no client setting to refuse a primary group. The aspect therefore includes `services.fleet-dns`, whose `fleet-dns-links` drops `~.` from every link and keeps the GEWIS domains ([services.fleet-dns](services-fleet-dns.md#links-claiming-everything)). The default route can stay: with `~.` on the global scope, no name falls through to a default-route link.
