#!/bin/bash
# VaultKit's tests with two computers and a real server. It must be built
# first, and so must these tests. Usage: Tests/server.sh VAULT-COMMAND
set -eu
here=$(cd "$(dirname "$0")" && pwd)
server=$here/../../server
port=$((20000 + RANDOM % 9000))
coproc S { exec "$server/test-server.sh" "$port" "http://localhost:$port" 2>/dev/null; }
read -r dir <&"${S[0]}"
export ARLEN_DATABASE_URL="host=$dir user=vault dbname=postgres" ARLEN_APP_ROOT="$server"
export VAULTSERVER_BACKUPS="$dir/backups"
finish() {
  "$dir/admin" stop || true
  # Its input closing is what ends the server and its database.
  eval "exec ${S[1]}>&-"
  wait "$S_PID" 2>/dev/null || true
  rm -rf "$dir"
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
chmod +x "$dir/admin"
trap finish EXIT
export VAULT_TEST_ADMIN="$dir/admin" VAULT_TEST_ADDRESS="http://localhost:$port"
VAULT_TEST_INVITATION=$("$dir/admin" invite)
export VAULT_TEST_INVITATION
"$here/../obj/vaultkit-test" "$1"
