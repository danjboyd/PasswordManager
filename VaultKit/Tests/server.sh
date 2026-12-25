#!/bin/bash
# VaultKit's tests with two computers and a real server. It must be built
# first, and so must these tests. Usage: Tests/server.sh VAULT-COMMAND
set -eu
here=$(cd "$(dirname "$0")" && pwd)
server=$here/../../server
port=$((20000 + RANDOM % 9000))
coproc S { exec "$server/test-server.sh" "$port" "http://localhost:$port" 2>/dev/null; }
read -r dir <&"${S[0]}"
# Another, for someone who uses two.
port2=$((port + 1))
{ coproc T { exec "$server/test-server.sh" "$port2" "http://localhost:$port2" 2>/dev/null; }; } 2>/dev/null
read -r dir2 <&"${T[0]}"
export ARLEN_DATABASE_URL="host=$dir user=vault dbname=postgres" ARLEN_APP_ROOT="$server"
export VAULTSERVER_BACKUPS="$dir/backups"
# Two small ones, whose pages for one password these tests can look at.
(cd "$here/../.." && cargo build --locked -q --example small-server -p vault-sync)
small=$here/../../target/debug/examples/small-server
port3=$((port + 2)) port4=$((port + 3))
"$small" $port3 >/dev/null 2>&1 & one=$!
"$small" $port4 >/dev/null 2>&1 & two=$!
export VAULT_TEST_SMALL="http://localhost:$port3 http://localhost:$port4"
finish() {
  kill $one $two || true
  "$dir/admin" stop || true
  # Its input closing is what ends the server and its database.
  eval "exec ${S[1]}>&-"
  eval "exec ${T[1]}>&-"
  wait 2>/dev/null || true
  rm -rf "$dir" "$dir2"
}
cat >"$dir/admin" <<EOF
#!/bin/sh
case \$1 in
stop) pkill -f "build/vaultserver --port $port\$"; for i in \$(seq 50); do pgrep -f "build/vaultserver --port $port\$" >/dev/null || exit 0; sleep 0.1; done; exit 1 ;;
start) setsid "$server/build/vaultserver" --port $port >>"$dir/server.log" 2>&1 </dev/null &
  for i in \$(seq 50); do curl -sf -o /dev/null "http://localhost:$port/v1/server" && exit 0; sleep 0.1; done; exit 1 ;;
restore) "$server/build/vaultserver" restore "\$(ls -t "$dir"/backups/vault-* | head -1)" --yes ;;
*) "$server/build/vaultserver" "\$@" ;;
esac
EOF
cat >"$dir2/admin" <<EOF
#!/bin/sh
export ARLEN_DATABASE_URL="host=$dir2 user=vault dbname=postgres"
exec "$server/build/vaultserver" "\$@"
EOF
chmod +x "$dir/admin" "$dir2/admin"
export VAULT_TEST_ADMIN2="$dir2/admin" VAULT_TEST_ADDRESS2="http://localhost:$port2"
trap finish EXIT
export VAULT_TEST_ADMIN="$dir/admin" VAULT_TEST_ADDRESS="http://localhost:$port"
VAULT_TEST_INVITATION=$("$dir/admin" invite)
export VAULT_TEST_INVITATION
"$here/../obj/vaultkit-test" "$1"
