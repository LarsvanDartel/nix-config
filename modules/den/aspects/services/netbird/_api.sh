# shellcheck shell=bash

# Shared prelude of the management API scripts; NETBIRD_API comes from runtimeEnv.
token="$(cat "$CREDENTIALS_DIRECTORY/api-token")"

req() {
  curl -sSf \
    -H "Authorization: Token $token" \
    -H "Content-Type: application/json" \
    "$@"
}

id_of() {
  jq -r --arg n "$1" '.[] | select(.name == $n) | .id' | head -n1
}
