#!/bin/bash
# Try the package on a clean machine that can be thrown away. Never run it on one
# that matters. It takes the package and the `vault` command:
#   machine-test.sh install vaultserver.deb ./vault
#   machine-test.sh after-reboot ./vault
#   machine-test.sh upgrade NEWER.deb ./vault
#   machine-test.sh remove
# It needs sudo without a password, and starts in the user's own closed folder.
set -euo pipefail
cd ~
chmod 700 ~
step=$1 ; shift
ok() { echo "ok     $*"; }
no() { echo "FAILED $*"; exit 1; }
pass='invented passphrase'
v() { file=$1; shift; "$vault" --file "$file" "$@"; }

works() { # both computers see a new entry
  printf '%s\nmade-up-secret\n' "$pass" | v a.db add "$1" --password >/dev/null
  echo "$pass" | v a.db sync >/dev/null
  echo "$pass" | v b.db sync >/dev/null
  echo "$pass" | v b.db get "$1" --show | grep -q made-up-secret || no "$1 didn't reach the other computer"
}

case $step in
  install)
    vault=$(realpath "$2")
    start=$SECONDS
    sudo apt-get update -q >/dev/null
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$(realpath "$1")" >apt.log 2>&1 || { tail apt.log; no install; }
    ok "installed after $((SECONDS - start)) s"
    address=$(hostname -I | cut -d' ' -f1)
    sudo vaultserver setup --address "$address" >setup.log 2>&1 || { cat setup.log; no setup; }
    ok "set up after $((SECONDS - start)) s"
    grep -q FAULT setup.log && no "$(cat setup.log)"
    # The first invitation, as one line of text beside the QR code.
    grep -Eo 'vault:[^ ]+|https://[^ ]+#[^ ]+' setup.log | head -1 >invitation
    [ -s invitation ] || { cat setup.log; no "no invitation"; }
    printf '%s\n%s\n' "$pass" "$pass" | v a.db start >/dev/null
    printf '%s\n%s\n' "$pass" "$(cat invitation)" | v a.db join >/dev/null || no join
    ok "joined after $((SECONDS - start)) s"
    (printf '%s\n%s\n' "$pass" "$pass" | v b.db pair "$address" >pair.log 2>&1) &
    for _ in $(seq 30); do code=$(grep -Eo '[0-9A-Z]{4,6}(-[0-9A-Z]{4,6})+' pair.log | head -1 || true); [ -z "$code" ] || break; sleep 1; done
    [ -n "$code" ] || { cat pair.log; no "no pairing code"; }
    printf '%s\n%s\n' "$pass" "$code" | v a.db allow --yes >/dev/null || no allow
    wait
    works First
    ok "two computers in step after $((SECONDS - start)) s"
    sudo vaultserver backup . || no "backup into a closed folder"
    works Later
    sudo vaultserver restore ./*.vaultbackup --yes >/dev/null || no "restore from a closed folder"
    echo "$pass" | v a.db sync --server-was-restored >/dev/null
    echo "$pass" | v b.db sync --server-was-restored >/dev/null
    works 'After a restore'
    ok "put back a backup kept in the user's own folder"
    sudo sh -c 'ls /var/lib/vaultserver' | grep -q carry && no "left a copy behind"
    sudo systemctl start vaultserver-nightly.service || no nightly
    systemctl is-active -q vaultserver-nightly.timer || no "the nightly timer is off"
    ok "nightly backup, by systemd"
    ;;
  after-reboot)
    vault=$(realpath "$1")
    for _ in $(seq 30); do sudo vaultserver doctor >doctor.log && break; sleep 1; done
    grep -q FAULT doctor.log && { cat doctor.log; no doctor; }
    works 'After a reboot'
    ok "it came back by itself"
    ;;
  upgrade)
    vault=$(realpath "$2")
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$(realpath "$1")" >apt.log 2>&1 || { tail apt.log; no upgrade; }
    sudo vaultserver doctor >doctor.log || { cat doctor.log; no doctor; }
    works 'After an upgrade'
    ok "a newer package kept everything"
    ;;
  remove)
    sudo apt-get purge -y -q vaultserver >apt.log 2>&1 || { tail apt.log; no purge; }
    systemctl is-active -q vaultserver && no "it still runs"
    sudo test -s /etc/vaultserver/certificate.pem || no "the certificate went"
    sudo -u postgres psql -Atc 'SELECT 1' vaultserver >/dev/null || no "the database went"
    ok "purging keeps what people stored"
    ;;
esac
