#!/bin/sh
# Try the Debian package on something like a new computer: the system folders are
# throwaway copies in a namespace of its own, with no home folders and no network.
# Usage: test.sh PACKAGE.deb CADDY VAULT, with a caddy program and the vault command.
#
# What this can't show: dpkg's own scripts, the services under systemd, separate
# users, and what the package needs that this computer happens to have. For those,
# use a clean machine.
set -eu
if [ "${1:-}" != inside ]; then
  here=$(cd "$(dirname "$0")" && pwd)
  deb=$(realpath "$1") caddy=$(realpath "$2") vault=$(realpath "$3")
  work=$(mktemp -d)
  pg=$(ls -d /usr/lib/postgresql/*/bin | tail -1)
  "$pg/initdb" -D "$work/data" -A trust -U postgres >"$work/pg.log" 2>&1
  "$pg/pg_ctl" -D "$work/data" -w -l "$work/pg.log" -o "-k $work -c listen_addresses=''" start >/dev/null
  trap '"$pg/pg_ctl" -D "$work/data" -m immediate stop >/dev/null; rm -r "$work"' EXIT
  mkdir "$work/ns" "$work/deb"
  cp "$caddy" "$work/caddy"
  cp "$vault" "$work/vault"
  cp "$here/test.sh" "$work/test.sh"
  dpkg-deb -x "$deb" "$work/deb"
  unshare -rmnpf --kill-child --mount-proc env -i PATH=/usr/bin:/usr/sbin LANG=C.UTF-8 TERM=xterm \
    ${KEEP:+KEEP="$KEEP"} \
    sh "$work/test.sh" inside "$work"
  exit
fi

work=$2
ip link set lo up
mount -t tmpfs none "$work/ns"
for d in usr/bin usr/lib etc var/lib; do
  mkdir -p "$work/ns/$d" "$work/ns/$d.w"
  mount -t overlay none -o "lowerdir=/$d,upperdir=$work/ns/$d,workdir=$work/ns/$d.w,userxattr" "/$d"
done
mount -t tmpfs none /home
mount -t tmpfs none /root
cp -r "$work/deb/usr/bin/vaultserver" /usr/bin/
cp -r "$work/deb/usr/lib/vaultserver" /usr/lib/
cp -r "$work/deb/etc/vaultserver" /etc/
cp "$work/caddy" /usr/bin/caddy
mkdir -p /etc/caddy /var/lib/vaultserver/backups
echo ':80 { root * /usr/share/caddy }' >/etc/caddy/Caddyfile
rm /etc/hosts
echo '127.0.0.1 vault.home.arpa localhost' >/etc/hosts

# Stand-ins for what needs a real machine.
stub() { rm -f "/usr/bin/$1"; cat >"/usr/bin/$1"; chmod 755 "/usr/bin/$1"; }
stub setpriv <<'S'
#!/bin/sh
case $* in *"--reuid postgres"*) export PGUSER=postgres PGDATABASE=postgres;; esac
while [ "$1" != -- ]; do shift; done
shift
exec "$@"
S
stub chgrp <<'S'
#!/bin/sh
exit 0
S
stub dpkg-query <<'S'
#!/bin/sh
echo " /etc/caddy/Caddyfile $(cat /etc/caddy/shipped)"
S
md5sum </etc/caddy/Caddyfile | cut -d' ' -f1 >/etc/caddy/shipped
stub systemctl <<S
#!/bin/sh
echo "systemctl \$*" >>$work/ns/systemctl
case \$* in
  "restart vaultserver.service"*)
    [ ! -s $work/ns/pid ] || { kill \$(cat $work/ns/pid); sleep 1; }
    env ARLEN_APP_ROOT=/usr/lib/vaultserver GNUSTEP_CONFIG_FILE=/usr/lib/vaultserver/GNUstep.conf \
      HOME=/var/lib/vaultserver setsid /usr/lib/vaultserver/vaultserver serve >>$work/ns/server.log 2>&1 &
    echo \$! >$work/ns/pid;;
  "reload-or-restart caddy.service")
    caddy reload --config /etc/caddy/Caddyfile --force >/dev/null 2>&1 ||
      HOME=/var/lib/caddy setsid caddy run --config /etc/caddy/Caddyfile >>$work/ns/caddy.log 2>&1 &
    sleep 1;;
esac
S
export PGHOST="$work" PGUSER=vaultserver HOME=/root
cd /
fine() { echo "ok   $*"; }
bad() { echo "BAD  $*"; tail -n 8 "$work/ns/server.log"; tail -n 5 "$work/ns/caddy.log"; exit 1; }
# At a terminal, as a person would.
terminal() { script -qec "$1" /dev/null; }
link() { grep -o 'https://[^ ]*#[^ ]*' | tr -d '\r' | tail -1; }

[ ! -e /home/* ] || bad "home folders are visible"
/usr/lib/vaultserver/vaultserver help >/dev/null 2>"$work/ns/err" && [ ! -s "$work/ns/err" ] ||
  bad "the program doesn't start alone: $(cat "$work/ns/err")"
fine "the program runs without any home folder"

start=$(date +%s)
printf '127.0.0.1\n' | terminal "vaultserver setup" >"$work/ns/setup" || { cat "$work/ns/setup"; bad "setup"; }
fine "setup asked one question and took $(($(date +%s) - start)) seconds"
grep -q 'No faults found' "$work/ns/setup" || { cat "$work/ns/setup"; bad "doctor"; }
[ -z "${KEEP:-}" ] || cp "$work/ns/setup" "$KEEP"
first=$(link <"$work/ns/setup")
grep -q '30;107m' "$work/ns/setup" || bad "no QR code"

export VAULT_FILE="$work/ns/v.db"
echo 'invented passphrase' | "$work/vault" start >/dev/null
printf 'invented passphrase\n%s\n' "$first" | "$work/vault" join >"$work/ns/connect" 2>&1 ||
  { cat "$work/ns/connect"; bad "the invitation"; }
echo 'invented passphrase' | "$work/vault" add Example --username ada >/dev/null
echo 'invented passphrase' | "$work/vault" sync >/dev/null || bad "syncing"
fine "a vault joined with the printed invitation and synced, by number"

before=$(md5sum </etc/vaultserver/certificate.pem)
vaultserver setup --address vault.home.arpa >"$work/ns/again" 2>&1 || { cat "$work/ns/again"; bad "setup, again"; }
[ "$before" = "$(md5sum </etc/vaultserver/certificate.pem)" ] || bad "the certificate changed"
! grep -q 'first invitation' "$work/ns/again" || bad "it made a needless invitation"
fine "setup again changed the address and kept the certificate"
VAULT_FILE="$work/ns/w.db"
echo 'invented passphrase' | "$work/vault" start >/dev/null
printf 'invented passphrase\n%s\n' "$(vaultserver invite)" | "$work/vault" join >"$work/ns/connect" 2>&1 ||
  { cat "$work/ns/connect"; bad "the invitation by name"; }
echo 'invented passphrase' | "$work/vault" sync >/dev/null || bad "syncing by name"
fine "a second vault joined by name"

kill "$(cat "$work/ns/pid")"
sleep 1
: >"$work/ns/caddy.log"
curl -ks -o /dev/null "https://vault.home.arpa/v1/sign-in/return?code=secretcode" || true
! grep -q 'secretcode\|remote_ip' "$work/ns/caddy.log" || bad "the proxy's log names callers"
fine "with the server down, the proxy writes no addresses or requests"

echo 'example.com { respond "mine" }' >/etc/caddy/Caddyfile
if vaultserver setup --address vault.home.arpa >"$work/ns/other" 2>&1; then bad "it replaced someone's site"; fi
grep -q 'settings were left alone' "$work/ns/other" && grep -q mine /etc/caddy/Caddyfile || bad "someone's site"
fine "another site's settings are left alone"

for a in 'bad name' 'a;b' '$(id)' 'x{}' '-x' 'nowhere.home.arpa'; do
  if vaultserver setup --address "$a" >/dev/null 2>&1; then bad "it took $a"; fi
done
if vaultserver setup --address example.com </dev/null >/dev/null 2>&1; then bad "it guessed"; fi
fine "bad addresses are refused"
echo "All passed."
