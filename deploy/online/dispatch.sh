#!/usr/bin/env bash
# Send only a test archive or an approval for the exact tested commit.
set -euo pipefail
umask 077
mode=${1:?test, preview or publish}
case "$mode" in
  test) archive=${2:?archive path} ;;
  preview|publish) archive=/dev/null ;;
  *) exit 2 ;;
esac
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
printf '%s\n' "$DELIVERY_KEY" > "$tmp/key"
printf '%s\n' "$DELIVERY_HOST_KEY" > "$tmp/known_hosts"
unset DELIVERY_KEY DELIVERY_HOST_KEY
token=$(curl --fail --silent --show-error -H "Authorization: bearer $ACTIONS_ID_TOKEN_REQUEST_TOKEN" \
  "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=campus-$mode" | jq -er .value)
echo "::add-mask::$token"
{ printf '%s\n%s\n' "$mode" "$token"; cat "$archive"; } |
  ssh -T -F /dev/null -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=30 \
    -o ServerAliveInterval=20 -o StrictHostKeyChecking=yes -o HostKeyAlgorithms=ssh-ed25519 \
    -o UserKnownHostsFile="$tmp/known_hosts" -i "$tmp/key" "campus-delivery@$DELIVERY_HOST"
