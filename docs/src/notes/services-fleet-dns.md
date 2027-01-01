# services.fleet-dns

Source: `modules/den/aspects/services/fleet-dns.nix`.

## The global scope

On every network, voyager resolves public names through the fleet's unbound instead of the network's resolvers. The fleet's resolvers validate DNSSEC and block the oisd list, and the network sees only WireGuard traffic instead of every name voyager looks up. resolved's global DNS is the local forwarder, `127.0.0.1:<port>`, with `Domains=~.`. The global `~.` takes every name that no link claims more specifically. Mesh names therefore still go to `wt0`, GEWIS names to `nb-gewis`, and names under the uplink's own search domain (`home` on the home LAN) to the uplink's resolvers.

## Links claiming everything

A link that also claims `~.` ties with the global scope. On a tie, resolved asks both and takes the first answer. Two links do: the `eduVPN` profile eduvpn-client creates (`ipv4.dns-search ~.,tue.nl`), and `nb-gewis`, because GEWIS's nameserver group is primary ([services.netbird-gewis](services-netbird-gewis.md#gewis-names-only)). `fleet-dns-links` drops `~.` from every link and keeps the link's other domains. eduVPN keeps `tue.nl` on TU/e's resolvers through the tunnel. A path unit on `/run/systemd/resolve/netif` reruns it, because resolved rewrites a link's file there whenever the link's DNS changes.

## Why a local forwarder

resolved cannot fail over between scopes. If the global scope pointed straight at the mesh resolvers, a mesh outage would take down all DNS. NetBird deploys no relay, so the mesh drops on any network that blocks UDP 51820. The local unbound forwards to endeavour and gaia with `forward-first`, so when both fail, it recurses on its own from the current network. It goes back to forwarding once its infra cache probes them again. `fast-server-permil` makes it pick the lowest-RTT forwarder rather than a random one within its 400 ms band, and from home and campus that is endeavour. Measured from campus, endeavour's answers pick CDN servers as close as TU/e's do, and gaia's sometimes pick farther ones.

## Mesh down at boot

Until NetBird brings `wt0` up, nothing routes the mesh's IPv6 prefix, over which the forwarders are asked, so queries to endeavour and gaia leave through the uplink's default route and are dropped. unbound waits out its timeouts before `forward-first` falls back, and in the meantime resolved and every client time out. NetBird needs DNS for `netbird.lvdar.nl` to bring `wt0` up, so every boot hung until a manual bypass. `fleet-dns-mesh-route` installs `unreachable <meshPrefix>` at the maximum metric before unbound starts. While `wt0` is down, sends to the forwarders fail at once (`EHOSTUNREACH`), and `forward-first` falls back to recursion within the first query. Once `wt0` is up, its kernel route for the same prefix, at a lower metric, takes precedence. The prefix must equal `wt0`'s: a longer one would win over the mesh by longest-prefix match. In a network namespace where the uplink arrived 4 s after unbound started, the first query after the uplink came up was answered within a second. Without the route, no query was answered within 130 s.

## Campus-only answers

Web traffic keeps its campus source whichever resolver answered, because routing does not depend on DNS. What can depend on the resolver is the answer itself, when a zone gives campus resolvers a different view. `campusDomains` (`tue.nl`) therefore always go to TU/e's resolvers. Off campus, those resolvers still answer `tue.nl` authoritatively but do not recurse: for a delegated name such as `www.tue.nl` (`w3.tue.nl` is at Amazon) they return a referral. The zones are therefore `stub-zone`s, whose referrals unbound follows; as `forward-zone`s, such names got an empty answer. `stub-first` falls back to normal resolution. They are `domain-insecure`, because a campus-only answer need not be covered by the public zone's signatures.

## Captive portals

Before a captive portal's login, the mesh is down and the network often blocks recursion, so nothing resolves, not even the portal's own name. `fleet-dns bypass` starts `fleet-dns-bypass.service`, which writes `/run/systemd/resolved.conf.d/fleet-dns-bypass.conf`, resetting the global `DNS=` and `Domains=`, and reloads resolved. Names then go to the network's resolvers through its default-route link. `fleet-dns restore` stops the unit, which removes the drop-in. Nothing wants the unit, and the drop-in lives in `/run`, so a reboot always starts on the fleet's resolvers. A polkit rule lets `wheel` start and stop that one unit without a password.

## The bar widget

The aspect adds the `cosmos/fleet-dns` noctalia plugin (`_fleet-dns/`) to its users and places its widget after netbird. Every 10 s it runs `fleet-dns status`, which reports whether the bypass is on, whether the local unbound answers, and each forwarder's response time to `. NS`. The shield is `tertiary` (the theme's aqua) on the fleet's resolvers, `secondary` with an exclamation mark when no forwarder answers and unbound recurses itself, and `error` when bypassed or when the local unbound does not answer. Click toggles the bypass; right-click refreshes. After logging in to a portal, the forwarders in the tooltip turn reachable once the mesh is back: that is the moment to restore.
