# shellcheck shell=bash disable=SC2154

# Reconciles management with $DESIRED (rendered by services.netbird); objects are matched by name.
# A refused non-PAT token is a fresh install (benign); a refused PAT exits non-zero so notify-failure alerts.
body="$(mktemp)"
trap 'rm -f "$body"' EXIT

if ! code="$(curl -sS -o "$body" -w '%{http_code}' \
  -H "Authorization: Token $token" \
  -H "Content-Type: application/json" \
  "$NETBIRD_API/peers")"; then
  code=000
fi

case "$code" in
2*)
  peers="$(cat "$body")"
  ;;
401 | 403)
  case "$token" in
  nbp_*)
    echo "netbird: management refused the API token (HTTP $code)." >&2
    echo "netbird: netbird/api-token is invalid or expired. Nothing can be published until it is replaced — existing services keep working, so this does not show up as an outage." >&2
    exit 1
    ;;
  *)
    echo "netbird: no API token yet; nothing to do"
    exit 0
    ;;
  esac
  ;;
000)
  echo "netbird: management not reachable yet; nothing to do"
  exit 0
  ;;
*)
  echo "netbird: management returned HTTP $code; nothing to do"
  exit 0
  ;;
esac

groups="$(req "$NETBIRD_API/groups")"
gid() { id_of "$1" <<<"$groups"; }

# Unresolved names are dropped, not fatal: a half-enrolled fleet must not lock out the rest.
peer_ids() {
  jq -nc --argjson peers "$peers" --argjson want "$1" \
    '[$peers[] | select(.name as $n | $want | index($n)) | .id] | sort'
}

# Peer groups hold peers, not users, so creating them is fine (unlike distribution groups below).
ensure_group() {
  local gname="$1" want="$2" id have
  id="$(gid "$gname")"

  if [ -z "$id" ]; then
    echo "netbird: creating peer group $gname"
    req -X POST -d "$(jq -n --arg n "$gname" --argjson p "$want" '{name: $n, peers: $p}')" \
      "$NETBIRD_API/groups" >/dev/null || echo "netbird: WARNING group $gname not created"
    groups="$(req "$NETBIRD_API/groups")"
    return
  fi

  have="$(jq -c --arg n "$gname" '[.[] | select(.name == $n) | .peers[]?.id] | sort' <<<"$groups")"
  if [ "$have" != "$(jq -cS . <<<"$want")" ]; then
    echo "netbird: updating peer group $gname"
    req -X PUT -d "$(jq -n --arg n "$gname" --argjson p "$want" '{name: $n, peers: $p}')" \
      "$NETBIRD_API/groups/$id" >/dev/null || echo "netbird: WARNING group $gname not updated"
    groups="$(req "$NETBIRD_API/groups")"
  fi
}

mesh_peers="$(peer_ids "$(jq -c '[.groups[][]] | unique' "$DESIRED")")"

if [ "$(jq '.policies | length' "$DESIRED")" -eq 0 ]; then
  :
elif [ "$(jq length <<<"$mesh_peers")" -eq 0 ]; then
  echo "netbird: no peer named in mesh.groups exists yet; leaving mesh policy alone"
else
  while read -r gname; do
    ensure_group "$gname" "$(peer_ids "$(jq -c --arg n "$gname" '.groups[$n]' "$DESIRED")")"
  done < <(jq -r '.groups | keys[]' "$DESIRED")

  # Created empty and never passed to ensure_group: a setup key or network resource fills them, and ensure_group would empty them.
  while read -r gname; do
    if [ -z "$(gid "$gname")" ]; then
      echo "netbird: creating group $gname"
      req -X POST -d "$(jq -n --arg n "$gname" '{name: $n, peers: []}')" "$NETBIRD_API/groups" >/dev/null ||
        echo "netbird: WARNING group $gname not created"
      groups="$(req "$NETBIRD_API/groups")"
    fi
  done < <(jq -r '.emptyGroups[]' "$DESIRED")

  # Keeps a network's one resource or router ($1) equal to $2, comparing only the declared fields.
  sync_part() {
    local url="$NETBIRD_API/networks/$3/$1" have
    have="$(req "$url" | jq -c '. // []')"
    if [ "$(jq length <<<"$have")" -eq 0 ]; then
      req -X POST -d "$2" "$url" >/dev/null || echo "netbird: WARNING network $1 not created"
    elif ! jq -e --argjson want "$2" '.[0]
      | if has("groups") then .groups |= map(.id) else . end
      | with_entries(select(.key | in($want))) == $want' <<<"$have" >/dev/null; then
      echo "netbird: updating network $1"
      req -X PUT -d "$2" "$url/$(jq -r '.[0].id' <<<"$have")" >/dev/null ||
        echo "netbird: WARNING network $1 not updated"
    fi
  }

  existing_networks="$(req "$NETBIRD_API/networks" | jq -c '. // []')"
  while read -r net; do
    nname="$(jq -r .name <<<"$net")"
    router="$(jq -r --argjson net "$net" '[.[] | select(.name == $net.router) | .id] | first // empty' <<<"$peers")"
    group="$(gid "$(jq -r .group <<<"$net")")"
    if [ -z "$router" ] || [ -z "$group" ]; then
      echo "netbird: network $nname waiting on its router or group"
      continue
    fi
    nid="$(id_of "$nname" <<<"$existing_networks")"
    if [ -z "$nid" ]; then
      echo "netbird: creating network $nname"
      nid="$(req -X POST -d "$(jq -n --arg n "$nname" '{name: $n}')" "$NETBIRD_API/networks" | jq -r .id)" || {
        echo "netbird: WARNING network $nname not created"
        continue
      }
    fi
    sync_part resources "$(jq -c --arg g "$group" '{name, address: .cidr, enabled: true, groups: [$g]}' <<<"$net")" "$nid"
    # No masquerade: the router sees who connects.
    sync_part routers "$(jq -nc --arg p "$router" '{peer: $p, metric: 100, masquerade: false, enabled: true}')" "$nid"
  done < <(jq -c '.networks[]' "$DESIRED")

  jq -r --argjson d "$(jq '[.networks[].name]' "$DESIRED")" --arg p "$(jq -r .prefix "$DESIRED")" '
    .[] | select(.name | startswith($p)) | select(.name | IN($d[]) | not) | "\(.id) \(.name)"' \
    <<<"$existing_networks" |
    while read -r id name; do
      echo "netbird: removing network $name"
      req -X DELETE "$NETBIRD_API/networks/$id" >/dev/null ||
        echo "netbird: WARNING network $name not removed"
    done

  resolved="$(jq --argjson groups "$groups" '
    def gid($n): [$groups[] | select(.name == $n) | .id] | first;
    .policies | map(.rules |= map(.sources |= map(gid(.)) | .destinations |= map(gid(.))))' "$DESIRED")"

  jq -r '.[] | select(any(.rules[]; any(.sources[], .destinations[]; . == null)))
    | "netbird: policy \(.name) waiting on its groups"' <<<"$resolved"

  desired_policies="$(jq -c '[.[] | select(all(.rules[]; all(.sources[], .destinations[]; . != null)))]' <<<"$resolved")"
  existing_policies="$(req "$NETBIRD_API/policies")"

  jq -c '.[]' <<<"$desired_policies" | while read -r pol; do
    pname="$(jq -r .name <<<"$pol")"
    pid="$(id_of "$pname" <<<"$existing_policies")"

    if [ -z "$pid" ]; then
      echo "netbird: creating policy $pname"
      req -X POST -d "$pol" "$NETBIRD_API/policies" >/dev/null ||
        echo "netbird: WARNING policy $pname not created"
      continue
    fi

    # Compare only declared fields: the API echoes groups, counts and ids, which would rewrite every tick.
    current="$(jq -cS --arg n "$pname" '.[] | select(.name == $n)
      | {name, description, enabled,
         rules: [.rules[] | {name, enabled, action, bidirectional,
                             protocol, ports, port_ranges,
                             sources: [.sources[].id],
                             destinations: [.destinations[].id]}]}' <<<"$existing_policies")"
    want="$(jq -cS '{name, description, enabled,
      rules: [.rules[] | {name, enabled, action, bidirectional,
                          protocol, ports: (.ports // null),
                          port_ranges: (.port_ranges // null),
                          sources, destinations}]}' <<<"$pol")"
    if [ "$current" != "$want" ]; then
      echo "netbird: updating policy $pname"
      req -X PUT -d "$pol" "$NETBIRD_API/policies/$pid" >/dev/null ||
        echo "netbird: WARNING policy $pname not updated"
    fi
  done

  # Prune undeclared prefixed policies (against all declared, resolved or not): a renamed one would keep its grant.
  jq -r --argjson d "$(jq '[.policies[].name]' "$DESIRED")" --arg p "$(jq -r .prefix "$DESIRED")" '
    .[] | select(.name | startswith($p)) | select(.name | IN($d[]) | not) | "\(.id) \(.name)"' \
    <<<"$existing_policies" |
    while read -r id name; do
      echo "netbird: removing policy $name"
      req -X DELETE "$NETBIRD_API/policies/$id" >/dev/null ||
        echo "netbird: WARNING policy $name not removed"
    done

  # Disabled, not deleted: re-enabling Default in the dashboard is the rebuild-free way back to All -> All.
  default_id="$(jq -r '.[] | select(.name == "Default" and .enabled) | .id' <<<"$existing_policies" | head -n1)"
  if [ -n "$default_id" ]; then
    echo "netbird: disabling the built-in All -> All policy"
    req -X PUT -d "$(jq -c --arg id "$default_id" '.[] | select(.id == $id)
      | .enabled = false
      | .rules |= map(.enabled = false)
      | {name, description, enabled,
         rules: [.rules[] | {name, description, enabled, action, bidirectional, protocol,
                             sources: [.sources[].id],
                             destinations: [.destinations[].id]}]}' <<<"$existing_policies")" \
      "$NETBIRD_API/policies/$default_id" >/dev/null ||
      echo "netbird: WARNING could not disable the Default policy"
  fi
fi

# JWT group sync is off by default; without it every bearer check fails closed. Merge into the current
# settings: a wholesale PUT resets network ranges and expiry policy. See docs/src/notes/services-netbird.md#peer-approval.
account="$(req "$NETBIRD_API/accounts" | jq '.[0]')"
expose_group="$(jq -r '.settings.peerExposeGroup // empty' "$DESIRED")"
expose_gid=""
if [ -n "$expose_group" ]; then
  expose_gid="$(gid "$expose_group")"
  [ -n "$expose_gid" ] || echo "netbird: waiting on group $expose_group before enabling peer expose"
fi

settings="$(jq --argjson want "$(jq .settings.account "$DESIRED")" \
  --arg group "$expose_group" --arg gid "$expose_gid" '.settings * $want
  | if $group == "" then .peer_expose_enabled = false
    elif $gid != "" then .peer_expose_enabled = true | .peer_expose_groups = [$gid]
    else . end' <<<"$account")"

if [ "$(jq -cS . <<<"$settings")" != "$(jq -cS .settings <<<"$account")" ]; then
  echo "netbird: updating account settings"
  req -X PUT -d "$(jq -n --argjson s "$settings" '{settings: $s}')" \
    "$NETBIRD_API/accounts/$(jq -r .id <<<"$account")" >/dev/null ||
    echo "netbird: WARNING could not update account settings"
fi

# Primary would make all DNS fail wherever the mesh does. See docs/src/notes/services-netbird.md#mesh-dns-scope.
if [ "$(jq '.nameserver != null' "$DESIRED")" = "true" ]; then
  want_peers="$(jq -c .nameserver.peers "$DESIRED")"
  dns_ips="$(jq -c --argjson want "$want_peers" '[$want[] as $n | .[] | select(.name == $n) | .ip]' <<<"$peers")"
  all_gid="$(gid All)"

  if [ "$(jq length <<<"$dns_ips")" != "$(jq length <<<"$want_peers")" ] || [ -z "$all_gid" ]; then
    echo "netbird: waiting on peers/group All before setting DNS"
  else
    desired_ns="$(jq -c --argjson ips "$dns_ips" --arg group "$all_gid" '.nameserver
      | {name, description, enabled: true, groups: [$group], primary: false, domains,
         search_domains_enabled: false,
         nameservers: [$ips[] | {ip: ., ns_type: "udp", port: 53}]}' "$DESIRED")"
    ns_name="$(jq -r .name <<<"$desired_ns")"
    existing_ns="$(req "$NETBIRD_API/dns/nameservers")"
    ns_id="$(id_of "$ns_name" <<<"$existing_ns")"

    if [ -z "$ns_id" ]; then
      echo "netbird: pointing every peer at $(jq -r 'join(", ")' <<<"$dns_ips") for DNS"
      req -X POST -d "$desired_ns" "$NETBIRD_API/dns/nameservers" >/dev/null ||
        echo "netbird: WARNING resolver not created"
    else
      # Only PUT on a real change: each write pushes a new network map to every peer.
      current="$(jq -cS --arg n "$ns_name" '.[] | select(.name == $n)
        | {name, description, nameservers, enabled, groups, primary, domains, search_domains_enabled}' \
        <<<"$existing_ns")"
      if [ "$current" != "$(jq -cS . <<<"$desired_ns")" ]; then
        echo "netbird: updating the fleet resolvers"
        req -X PUT -d "$desired_ns" "$NETBIRD_API/dns/nameservers/$ns_id" >/dev/null ||
          echo "netbird: WARNING resolver not updated"
      fi
    fi
  fi
fi

# Never create a distribution group: API-created groups stay issued=api, which JWT sync never fills,
# so the gate admits nobody. A member's first login creates it; the next tick wires the service.
jq -r --argjson have "$groups" '
  [$have[] | select(.issued != "jwt") | .name] as $notjwt
  | [.services[] | select(.auth.bearer_auth.enabled) | .auth.bearer_auth.distribution_groups[]]
  | unique | map(select(. as $g | $notjwt | index($g))) | .[]
  | "netbird: WARNING group \(.) exists but was not issued by JWT sync; delete it and log in again, or nobody will ever match it"' \
  "$DESIRED"

annotated="$(jq --argjson peers "$peers" --argjson groups "$groups" '
  def peer_id($n): ([$peers[] | select(.name == $n) | .id] | first);
  def group_id($n): ([$groups[] | select(.name == $n and .issued == "jwt") | .id] | first);
  .services | map(
    .targets |= map(.target_id = peer_id(.peer))
    | .auth.bearer_auth.distribution_groups |= map({name: ., id: group_id(.)})
  )' "$DESIRED")"

# Unresolved names warn, not fail: a missing peer holds the service back, a missing group is left out of the gate.
jq -r '.[] | select(any(.targets[]; .target_id == null))
  | "netbird: \(.name) waiting on " + ([.targets[] | select(.target_id == null) | "peer " + .peer] | join(", "))' \
  <<<"$annotated"

jq -r '.[] | select(.auth.bearer_auth.enabled and any(.auth.bearer_auth.distribution_groups[]; .id == null))
  | "netbird: \(.name) gate omits "
    + ([.auth.bearer_auth.distribution_groups[] | select(.id == null) | .name] | join(", "))
    + " — no such jwt-issued group yet"' <<<"$annotated"

# `any`, not `all`: an absent group has no members, so publishing with the resolved ones admits the same
# people without freezing unrelated changes. None resolving is a skip: an empty list is not a narrower gate.
desired_services="$(jq '
  [.[] | select(all(.targets[]; .target_id != null)
                and ((.auth.bearer_auth.enabled | not)
                     or any(.auth.bearer_auth.distribution_groups[]; .id != null)))]
  | map(.targets |= map(del(.peer))
        | .auth.bearer_auth.distribution_groups |= map(select(.id != null) | .id))' <<<"$annotated")"

existing="$(req "$NETBIRD_API/reverse-proxies/services")"

# Both sides share one normaliser: the API adds per-target fields and reports an unset listen_port as 0.
norm='def n: {
    name, domain, mode, enabled,
    listen_port: (.listen_port // 0),
    pass_host_header: (.pass_host_header // false),
    crowdsec: (.access_restrictions.crowdsec_mode // "off"),
    bearer_enabled: (.auth.bearer_auth.enabled // false),
    bearer_groups: (
      if (.auth.bearer_auth.enabled // false)
      then ((.auth.bearer_auth.distribution_groups // []) | map(select(. != null and . != "")) | sort)
      else [] end
    ),
    targets: ([.targets[] | {port, protocol, target_type, target_id}] | sort_by(.target_id, .port))
  }; n'

jq -c '.[]' <<<"$desired_services" | while read -r svc; do
  name="$(jq -r .name <<<"$svc")"
  id="$(id_of "$name" <<<"$existing")"

  # Warn and continue per service: a 409 (domain owned by a hand-made service) must not stop the rest.
  if [ -z "$id" ]; then
    echo "netbird: creating $name"
    req -X POST -d "$svc" "$NETBIRD_API/reverse-proxies/services" >/dev/null ||
      echo "netbird: WARNING $name not created — domain or listen port already taken; if a rename is in flight this clears on the next tick"
    continue
  fi

  # PUT only on a real difference: each PUT re-provisions the service (certificate, IdP discovery fetch).
  current="$(jq -cS --arg n "$name" "[.[] | select(.name == \$n)][0] | $norm" <<<"$existing")"
  if [ "$current" != "$(jq -cS "$norm" <<<"$svc")" ]; then
    echo "netbird: updating $name"
    req -X PUT -d "$svc" "$NETBIRD_API/reverse-proxies/services/$id" >/dev/null ||
      echo "netbird: WARNING $name not updated"
  fi
done

# Prune against $annotated, not $desired_services: a declared service whose peer is offline must stay.
jq -r --arg p "$(jq -r .prefix "$DESIRED")" --argjson d "$annotated" '
  [$d[].name] as $declared
  | .[] | select(.name | startswith($p)) | select(.name | IN($declared[]) | not) | "\(.id) \(.name)"' \
  <<<"$existing" |
  while read -r id name; do
    echo "netbird: removing $name"
    req -X DELETE "$NETBIRD_API/reverse-proxies/services/$id" >/dev/null
  done
