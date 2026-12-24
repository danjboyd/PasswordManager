#!/bin/sh
# Start a server with its own PostgreSQL in a new folder, for tests. Prints
# its folder, then runs until its input closes. Usage: test-server.sh PORT
set -eu
here=$(cd "$(dirname "$0")" && pwd)
dir=$(mktemp -d "${TMPDIR:-/tmp}/vaultserver.XXXXXX")
pg=$(pg_config --bindir 2>/dev/null || ls -d /usr/lib/postgresql/*/bin | tail -1)
[ -x "$pg/initdb" ] || pg=$(ls -d /usr/lib/postgresql/*/bin | tail -1)
"$pg/initdb" -D "$dir/data" -A trust -U vault >"$dir/pg.log" 2>&1
"$pg/pg_ctl" -D "$dir/data" -w -l "$dir/pg.log" -o "-k $dir -c listen_addresses=''" start >/dev/null
export ARLEN_DATABASE_URL="host=$dir user=vault dbname=postgres"
export ARLEN_APP_ROOT="$here"
server=
stop() {
  [ -z "$server" ] || kill "$server" 2>/dev/null || true
  [ -z "$server" ] || wait "$server" 2>/dev/null || true
  "$pg/pg_ctl" -D "$dir/data" -m immediate stop >/dev/null 2>&1 || true
}
trap stop EXIT INT TERM
"$here/build/vaultserver" setup --name Test --address "${2:-https://localhost}" >&2
# A company's sign-in must have a certificate this computer trusts. Tests give a
# list of their own, which only this one program sees.
set -- "$1" "$here/build/vaultserver" --port "$1"
if [ -n "${VAULTSERVER_TEST_CA:-}" ]; then
  set -- "$1" unshare -rm sh -c 'mount --bind "$VAULTSERVER_TEST_CA" /etc/ssl/certs/ca-certificates.crt
    exec "$@"' sh "$2" "$3" "$4"
fi
port=$1
shift
"$@" >"$dir/server.log" 2>&1 &
server=$!
for i in $(seq 100); do
  curl -sf -o "$dir/up" "http://127.0.0.1:$port/v1/server" && break
  kill -0 "$server" 2>/dev/null || { cat "$dir/server.log" >&2; exit 1; }
  sleep 0.1
done
echo "$dir"
cat >/dev/null
