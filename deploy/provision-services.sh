#!/bin/sh
# Run once after Flyway. Each runtime mounts only its own credential directory.
set -eu
umask 077
random_key() { head -c 48 /dev/urandom | base64 | tr -d '\n'; }
write_secret() {
    printf '%s' "$2" > "$1.tmp"
    chown 10001:10001 "$1.tmp"
    chmod 0400 "$1.tmp"
    mv "$1.tmp" "$1"
}
# Reuse an existing mesh key even if just one service volume was replaced.
mesh=
for service in platform seat approval repair; do
    path="/credentials/$service/campus.internal.token"
    if [ -s "$path" ]; then mesh=$(cat "$path"); break; fi
done
if [ -z "$mesh" ]; then mesh=$(random_key); fi
for service in platform seat approval repair; do
    dir="/credentials/$service"
    keyfile="$dir/spring.datasource.password"
    if [ ! -s "$keyfile" ]; then write_secret "$keyfile" "$(random_key)"; fi
    write_secret "$dir/campus.internal.token" "$mesh"
    export SERVICE_ROLE="campus_$service" SERVICE_PASSWORD
    SERVICE_PASSWORD=$(cat "$keyfile")
    psql -X -v ON_ERROR_STOP=1 -q -f /setup/service-grants.sql
done
