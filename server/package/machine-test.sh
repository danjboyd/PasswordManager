#!/bin/bash
# Try the package on a clean machine that can be thrown away. Never run it on one
# that matters. It takes the package and the `vault` command:
#   machine-test.sh install vaultserver.deb ./vault
#   machine-test.sh after-reboot ./vault
#   machine-test.sh upgrade NEWER.deb ./vault
#   machine-test.sh remove
# and on a second clean machine at the same address, with a.db and b.db from the
# first, and one of its nightly backups:
#   machine-test.sh lost vaultserver.deb ./vault BACKUP
# or, for the containers, with the folder container/ here:
#   machine-test.sh containers vaultserver.deb ./vault
#   machine-test.sh after-reboot ./vault
# It needs sudo without a password, and starts in the user's own closed folder.
set -euo pipefail
cd ~
chmod 700 ~
step=$1 ; shift
ok() { echo "ok     $*"; }
no() { echo "FAILED $*"; exit 1; }
pass='invented passphrase'
v() { file=$1; shift; "$vault" --file "$file" "$@"; }

page() {
  at=https://$(hostname -I | cut -d' ' -f1)
  curl -ksf "$at/get" | grep -q page.js || no "the page for Send to computer"
  [ "$(curl -ksf "$at/get/page.wasm" | head -c 4 | od -An -tx1)" = ' 00 61 73 6d' ] || no "the page's code"
  ok "the page for Send to computer is there"
}
works() { # both computers see a new entry
  printf '%s\nmade-up-secret\n' "$pass" | v a.db add "$1" --password >/dev/null
  echo "$pass" | v a.db sync >/dev/null
  echo "$pass" | v b.db sync >/dev/null
  echo "$pass" | v b.db get "$1" --show | grep -q made-up-secret || no "$1 didn't reach the other computer"
}

connect() { # two computers, the first with the invitation
  [ -s invitation ] || { cat setup.log; no "no invitation"; }
  printf '%s\n%s\n' "$pass" "$pass" | v a.db start >/dev/null
  printf '%s\n%s\n' "$pass" "$(cat invitation)" | v a.db join >/dev/null || no join
  ok "joined after $((SECONDS - start)) s"
  (printf '%s\n%s\n' "$pass" "$pass" | v b.db pair "$address" >pair.log 2>&1) &
  for _ in $(seq 30); do code=$(grep -Eo '[0-9A-Z]{4,6}(-[0-9A-Z]{4,6})+' pair.log | head -1 || true); [ -z "$code" ] || break; sleep 1; done
  [ -n "$code" ] || { cat pair.log; no "no pairing code"; }
  printf '%s\n%s\n' "$pass" "$code" | v a.db allow --yes >/dev/null || no allow
  wait
}
restored() { # with a name for the entry that shows it works
  echo "$pass" | v a.db sync --server-was-restored >/dev/null
  echo "$pass" | v b.db sync --server-was-restored >/dev/null
  works "${1:-After a restore}"
}
server() { # its command, wherever it is
  if [ -d ~/container ]; then
    (cd ~/container && sudo docker compose exec -T server vaultserver "$@")
  else
    sudo vaultserver "$@"
  fi
}

case $step in
  containers)
    vault=$(realpath "$2") package=$(realpath "$1")
    start=$SECONDS
    sudo apt-get update -q >/dev/null
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q docker.io docker-compose-v2 docker-buildx >apt.log 2>&1 || { tail apt.log; no docker; }
    ok "docker after $((SECONDS - start)) s"
    sudo container/build.sh "$package" >build.log 2>&1 || { cat build.log; no build; }
    ok "image built after $((SECONDS - start)) s. People will download it instead"
    address=$(hostname -I | cut -d' ' -f1)
    cd container
    echo "VAULT_ADDRESS=$address" >.env
    sudo docker compose up -d --wait >../setup.log 2>&1 || { cat ../setup.log; no "docker compose"; }
    cd ..
    ok "set up after $((SECONDS - start)) s"
    server doctor >doctor.log || { cat doctor.log; no doctor; }
    server invite >setup.log
    grep -Eo 'https://[^ ]+#[^ ]+' setup.log | head -1 >invitation
    connect
    works First
    ok "two computers in step after $((SECONDS - start)) s"
    server backup | grep -Eo '/[^ ,]*[.]vaultbackup' >backup
    works Later
    server restore "$(cat backup)" --yes >/dev/null || no restore
    restored
    ok "put back a backup"
    (cd container && sudo docker compose cp server:/var/lib/vaultserver/backups ../kept >/dev/null 2>&1)
    sudo sh -c 'ls kept/*.vaultbackup' >/dev/null || no "copying the backups out"
    ok "backups can be copied out"
    page
    (cd container && sudo docker compose up -d --force-recreate --wait >/dev/null 2>&1)
    works 'After starting again'
    ok "new containers kept everything"
    ;;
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
    grep -Eo 'https://[^ ]+#[^ ]+' setup.log | head -1 >invitation
    connect
    works First
    ok "two computers in step after $((SECONDS - start)) s"
    [ -n "${OLD:-}" ] || page       # packages before Dec 28, 2026 have none
    sudo vaultserver backup . || no "backup into a closed folder"
    works Later
    sudo vaultserver restore ./*.vaultbackup --yes >/dev/null || no "restore from a closed folder"
    restored
    ok "put back a backup kept in the user's own folder"
    sudo sh -c 'ls /var/lib/vaultserver' | grep -q carry && no "left a copy behind"
    sudo systemctl start vaultserver-nightly.service || no nightly
    systemctl is-active -q vaultserver-nightly.timer || no "the nightly timer is off"
    ok "nightly backup, by systemd"
    ;;
  after-reboot)
    vault=$(realpath "$1")
    for _ in $(seq 30); do server doctor >doctor.log 2>&1 && break; sleep 1; done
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
    page
    ;;
  lost)
    # The first machine is gone, with everything on it but this backup.
    vault=$(realpath "$2") kept=$(realpath "$3")
    [ -s a.db ] && [ -s b.db ] || no "a.db and b.db from the first machine aren't here"
    start=$SECONDS
    sudo apt-get update -q >/dev/null
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$(realpath "$1")" >apt.log 2>&1 || { tail apt.log; no install; }
    sudo vaultserver setup --address "$(hostname -I | cut -d' ' -f1)" >setup.log 2>&1 || { cat setup.log; no setup; }
    # A stranger's server at the old address gets nothing.
    if echo "$pass" | v a.db sync >sync.log 2>&1; then no "a computer trusted a new server at the old address"; fi
    ok "a new server at the old address isn't trusted: $(tail -1 sync.log)"
    sudo vaultserver restore "$kept" --yes >restore.log 2>&1 || { cat restore.log; no restore; }
    sudo vaultserver doctor >doctor.log || { cat doctor.log; no doctor; }
    # Its certificate is new, so each computer asks its owner first.
    if echo "$pass" | v a.db sync >sync.log 2>&1; then no "a computer trusted another certificate by itself"; fi
    sudo vaultserver invite | grep -Eo 'https://[^ ]+#[^ ]+' | head -1 >invitation
    end=$(sed 's/.*[.]//' invitation | tr a-f A-F)
    for f in a.db b.db; do
      echo "$pass" | v $f server-moved --yes >moved.log 2>&1 || { cat moved.log; no server-moved; }
      grep -q "$end" moved.log || { cat moved.log; no "the invitation doesn't end with the fingerprint"; }
    done
    restored 'On a new machine'
    ok "everything is back on a new machine after $((SECONDS - start)) s"
    ;;
  remove)
    sudo apt-get purge -y -q vaultserver >apt.log 2>&1 || { tail apt.log; no purge; }
    systemctl is-active -q vaultserver && no "it still runs"
    sudo test -s /etc/vaultserver/certificate.pem || no "the certificate went"
    sudo -u postgres psql -Atc 'SELECT 1' vaultserver >/dev/null || no "the database went"
    ok "purging keeps what people stored"
    ;;
esac
