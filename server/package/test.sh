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
echo '127.0.0.1 vault.home.arpa send.example.com localhost' >/etc/hosts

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

# The page alone at a public name. Its certificate is the proxy's own here, and
# this computer is told to trust that, for want of an internet.
caddy_as_public() { sed -i 's/^send.example.com {/&\n\ttls internal/' /etc/caddy/Caddyfile; }
mkdir -p /usr/lib/vaultserver/get
printf 'vault.home.arpa\nsend.example.com\n' | terminal "vaultserver setup" >"$work/ns/split" 2>&1 || true
grep -q 'send.example.com' /etc/caddy/Caddyfile || { cat "$work/ns/split"; bad "setup didn't offer the split"; }
caddy_as_public
systemctl reload-or-restart caddy.service
sleep 1
page() { curl -ks --max-time 5 -o "$work/ns/body" -w '%{http_code}' --path-as-is "$@" || true; }
[ "$(page -X POST -H 'Content-Type: application/cbor' --data-binary x https://send.example.com/v1/sends)" = 400 ] ||
  bad "the page's relay"
for p in /v1/server /v1/session/challenge /v1/join /v1/pairings/00 /v1/users/00/log /v1/people/00/log /v1/vaults \
         /v1/notices /v1/sign-in / /get/../v1/server /get/%2e%2e/v1/server /get/..%2fv1/server //v1/server \
         /get/%2e%2e%2fv1/server /V1/server '/get/;/../../v1/server' /v1/sends/../server /v1/sends/00 /getx; do
  for m in GET POST PUT; do
    got=$(page -X $m "https://send.example.com$p")
    case "$m $p" in "POST /v1/sends/00") continue;; esac
    # A path under /get is the page's own to refuse. It must not be anything else's.
    [ "$got" = 404 ] && ! grep -aq 'Home' "$work/ns/body" || bad "the public name answers $m $p: $got"
  done
done
[ "$(page https://vault.home.arpa/v1/server)" = 200 ] || bad "the server from inside"
fine "at the page's name, nothing but the page and its relay answers"
# Someone outside who asks this computer for the private name.
ip addr add 203.0.113.9/32 dev lo
[ "$(page --interface 203.0.113.9 https://vault.home.arpa/v1/server)" = 000 ] || bad "outsiders reach the server"
[ "$(page --interface 203.0.113.9 -X POST -H 'Content-Type: application/cbor' --data-binary x https://send.example.com/v1/sends)" = 400 ] ||
  bad "outsiders don't reach the page"
ip addr del 203.0.113.9/32 dev lo
fine "outsiders can't get the rest by asking for the other name"
vaultserver doctor >"$work/ns/doctor" 2>&1 || true
grep -q "Browsers don't trust the certificate of https://send.example.com" "$work/ns/doctor" ||
  { cat "$work/ns/doctor"; bad "doctor and the page"; }
sed -i 's/^\t\tpath \/get \/get\/\*/\t\tpath \/*/' /etc/caddy/Caddyfile
systemctl reload-or-restart caddy.service
sleep 1
vaultserver doctor >"$work/ns/doctor" 2>&1 || true
grep -q 'reaches the whole server' "$work/ns/doctor" || { cat "$work/ns/doctor"; bad "doctor missed an open door"; }
fine "doctor sees when the page's name reaches too much"
vaultserver setup --address vault.home.arpa >/dev/null 2>&1 || true
grep -q 'send.example.com' /etc/caddy/Caddyfile || bad "setup again forgot the page's name"
vaultserver setup --address vault.home.arpa --page-address none >"$work/ns/none" 2>&1 || { cat "$work/ns/none"; bad "undoing the split"; }
! grep -q 'send.example.com\|@outside' /etc/caddy/Caddyfile || bad "the split is still there"
for a in vault.home.arpa 192.168.1.5 page.lan nowhere.example.com 'a;b'; do
  if vaultserver setup --address vault.home.arpa --page-address "$a" >/dev/null 2>&1; then bad "it took $a for the page"; fi
done
fine "setup keeps the split, ends it when told, and refuses useless names for the page"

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
