# services.campus-dns

Source: `modules/den/aspects/services/campus-dns.nix`.

## The gate

On a TU/e network, voyager resolves public names through the fleet's unbound instead of TU/e's resolvers. The fleet's resolvers validate DNSSEC and block the oisd list, and TU/e then sees only WireGuard traffic instead of every name voyager looks up. A NetworkManager dispatcher script asks the kernel how it would route to a TU/e address. When the route leaves from a 131.155.0.0/16 source, the script writes a resolved drop-in, `/run/systemd/resolved.conf.d/campus-dns.conf`, with `DNS=127.0.0.1:<port>` and `Domains=~.`, and reloads resolved. On any other network, or through eduVPN, it removes the drop-in. The global `~.` takes every name that no interface claims more specifically, so mesh names still go to `wt0` and GEWIS names to `nb-gewis`. This only works while GEWIS's agent claims no `~.` of its own ([services.netbird-gewis](services-netbird-gewis.md#gewis-names-only)). On a tie, resolved asks both scopes and takes the first answer, which is TU/e's.

## Why a local forwarder

resolved cannot fail over between scopes. If the global scope pointed straight at the mesh resolvers, a mesh outage would take down all DNS. NetBird deploys no relay, so the mesh drops on any network that blocks UDP 51820. The local unbound forwards to endeavour and gaia with `forward-first`, so when both fail it recurses on its own from the campus address. It goes back to forwarding once its infra cache probes them again. `fast-server-permil` makes it pick the lowest-RTT forwarder rather than a random one within its 400 ms band, and from campus that is endeavour. Measured from campus, endeavour's answers pick CDN servers as close as TU/e's do, and gaia's sometimes pick farther ones.

## Campus-only answers

Web traffic keeps its 131.155 source whichever resolver answered, because routing does not depend on DNS. What can depend on the resolver is the answer itself, when a zone gives campus resolvers a different view. `campusDomains` (`tue.nl`) therefore still goes to TU/e's resolvers, asked from voyager's campus address. Those zones are `domain-insecure`, because a campus-only answer need not be covered by the public zone's signatures.
