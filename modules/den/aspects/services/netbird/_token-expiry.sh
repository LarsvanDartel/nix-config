# shellcheck shell=bash

# Warns before the management PAT lapses: once expired, publishing is already frozen.
# Unreachable management or a refused token is reported by netbird-services; one fault, one alert.
if ! users="$(req "$NETBIRD_API/users" 2>/dev/null)"; then
  echo "netbird: management not reachable or token refused; expiry not checked"
  exit 0
fi

uid="$(jq -r 'map(select(.is_current == true)) | .[0].id // empty' <<<"$users")"
if [ -z "$uid" ]; then
  echo "netbird: no is_current user in /users; cannot tell which account this token belongs to"
  exit 0
fi

# Ours is the most recently used PAT (this script just used it); worst case warns about a sibling token.
latest="$(req "$NETBIRD_API/users/$uid/tokens" | jq -r 'sort_by(.last_used) | last')"
exp="$(jq -r '.expiration_date // empty' <<<"$latest")"
name="$(jq -r '.name // "?"' <<<"$latest")"

if [ -z "$exp" ]; then
  echo "netbird: token '$name' carries no expiration_date; nothing to warn about"
  exit 0
fi

# Management emits nanosecond precision, which GNU date will not parse.
exp_clean="$(sed -E 's/\.[0-9]+//' <<<"$exp")"
days=$((($(date -d "$exp_clean" +%s) - $(date +%s)) / 86400))

if [ "$days" -lt 0 ]; then
  echo "netbird: API token '$name' EXPIRED $((-days)) day(s) ago ($exp_clean)." >&2
  exit 1
fi

if [ "$days" -le "$WARN_DAYS" ]; then
  echo "netbird: API token '$name' expires in $days day(s), on $exp_clean." >&2
  echo "netbird: mint a replacement and put it in keys/netbird/api-token. Once it lapses nothing new can be published while everything already published keeps working — so there is no outage to notice." >&2
  exit 1
fi

echo "netbird: API token '$name' expires in $days day(s); nothing to do"
