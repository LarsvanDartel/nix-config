# app-dns — keeps the A, AAAA and HTTPS records of the names in $DESIRED; see services/app-ingress.nix.
# Only records with its comment are changed or removed. A name with any other address record is skipped.
# shellcheck shell=bash

mark=nix-app-ingress
zone=lvdar.nl
api=https://api.cloudflare.com/client/v4

call() {
  curl --silent --show-error --max-time 30 --retry 3 \
    --header @<(printf 'Authorization: Bearer %s' "$(cat "$CREDENTIALS_DIRECTORY/token")") \
    --header 'Content-Type: application/json' "$@" |
    jq --exit-status 'if .success then . else error(.errors | tostring) end'
}

id=$(call "$api/zones?name=$zone" | jq --raw-output '.result[0].id')
records=$(call "$api/zones/$id/dns_records?per_page=5000")

plan=$(jq --null-input --arg mark "$mark" --arg ipv4 "$IPV4" \
  --argjson records "$records" --slurpfile desired "$DESIRED" '
  ($records.result | map(select(.type | IN("A", "AAAA", "CNAME", "HTTPS")))) as $have
  | ($have | map(select(.comment == $mark))) as $mine
  | ($have | map(select(.comment != $mark) | .name) | unique) as $foreign
  | $desired[0] as $names
  | ($names | map(select(.name | IN($foreign[]) | not) | (
      {type: "A", name, content: $ipv4},
      {type: "AAAA", name, content: .address},
      (select(.https) | {type: "HTTPS", name, data: {priority: 1, target: ".", value: "alpn=\"h2\""}})
    ) + {ttl: 300, proxied: false, comment: $mark})) as $want
  | def key: .type + " " + .name;
    def body: {content: (if .type == "HTTPS" then null else .content end), data: (if .type == "HTTPS" then .data else null end), ttl};
  ($mine | group_by(key) | map({key: (.[0] | key), value: .[0]}) | from_entries) as $current
  | {
      skipped: ($names | map(.name | select(IN($foreign[])))),
      batch: {
        deletes: ($mine | map(select($current[key].id != .id or (key | IN($want[] | key) | not)) | {id})),
        patches: ($want | map(select($current[key] and ($current[key] | body) != body) | {id: $current[key].id} + .)),
        posts: ($want | map(select($current[key] | not)))
      }
    }')

jq --raw-output '.skipped[] | "warning: \(.) has a record that is not ours, skipped"' <<<"$plan"
if jq --exit-status '.batch | map(length) | add == 0' <<<"$plan" >/dev/null; then
  echo "up to date"
  exit 0
fi
jq --raw-output '.batch | "deleting \(.deletes | length), changing \(.patches | length), creating \(.posts | length)"' <<<"$plan"
# One batch is applied as a whole: a name never has its AAAA without its A.
jq '.batch' <<<"$plan" | call --request POST "$api/zones/$id/dns_records/batch" --data @- >/dev/null
