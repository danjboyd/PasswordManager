#!/bin/sh
# The vaultserver command, as installed. The program itself is in
# /usr/lib/vaultserver. It runs as the user `vaultserver`, never as root. This
# hands it over, and does the part of `setup` that needs root: the database, the
# certificate, the TLS proxy and the services.
set -eu
lib=/usr/lib/vaultserver
etc=/etc/vaultserver
user=vaultserver
caddyfile=/etc/caddy/Caddyfile
mark="# Written by vaultserver setup. It's written again each time, so change it there."

export ARLEN_APP_ROOT="$lib" GNUSTEP_CONFIG_FILE="$lib/GNUstep.conf"
export PGOPTIONS="-c client_min_messages=warning"

die() { echo "vaultserver: $*" >&2; exit 1; }

# As the server's own user, if this is root.
run() {
  if [ "$(id -u)" = 0 ]; then
    HOME=/var/lib/vaultserver setpriv --reuid "$user" --regid "$user" --init-groups --no-new-privs -- "$@"
  else
    "$@"
  fi
}

settings() {
  if [ -r "$etc/environment" ]; then
    set -a
    . "$etc/environment"
    set +a
  fi
}

ask() { # question, usual answer
  printf '%s%s ' "$1" "${2:+ [$2]}" >&2
  read -r answer || answer=
  [ -n "$answer" ] || answer=$2
}

is_ip() { echo "$1" | grep -Eq '^[0-9]+(\.[0-9]+){3}$'; }

# Names and numbers no public authority gives certificates for.
is_private() {
  is_ip "$1" && return 0
  case $1 in
    *.local|*.lan|*.home|*.internal|*.intranet|*.home.arpa|*.localdomain|*.test|localhost) return 0;;
    *.*) return 1;;
  esac
}

database() {
  # Someone who names a database looks after it.
  [ -z "${ARLEN_DATABASE_URL:-}" ] || return 0
  sql() { (cd / && setpriv --reuid postgres --regid postgres --init-groups -- psql -X -A -t -q -v ON_ERROR_STOP=1 -c "$1"); }
  has=$(sql "SELECT count(*) FROM pg_roles WHERE rolname = '$user'") ||
    die "PostgreSQL doesn't answer. Start it with: systemctl start postgresql"
  [ "$has" = 1 ] || sql "CREATE ROLE $user LOGIN"
  has=$(sql "SELECT count(*) FROM pg_database WHERE datname = '$user'")
  [ "$has" = 1 ] || sql "CREATE DATABASE $user OWNER $user ENCODING 'UTF8' TEMPLATE template0"
}

# Devices trust this one certificate and no other, so it's never replaced.
certificate() {
  if [ -s "$etc/certificate.pem" ] && [ -s "$etc/key.pem" ]; then
    return 0
  fi
  if is_ip "$host"; then names="IP:$host"; else names="DNS:$host"; fi
  (umask 077
   openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 7300 \
     -subj "/CN=Vault server" -addext "subjectAltName=$names" \
     -keyout "$etc/key.new" -out "$etc/certificate.new" 2>/dev/null) ||
    die "openssl couldn't make a certificate"
  chgrp caddy "$etc/key.new"
  chmod 640 "$etc/key.new"
  chmod 644 "$etc/certificate.new"
  mv "$etc/key.new" "$etc/key.pem"
  mv "$etc/certificate.new" "$etc/certificate.pem"
}

site() {
  echo "$1 {"
  [ "$2" = no ] || printf '\ttls %s %s\n' "$etc/certificate.pem" "$etc/key.pem"
  printf '\treverse_proxy 127.0.0.1:7443\n}\n'
}

proxy() {
  # What Debian ships, or what this wrote before, may be replaced. Nothing else.
  shipped=$(dpkg-query -W -f='${Conffiles}\n' caddy 2>/dev/null | awk -v f="$caddyfile" '$1 == f { print $2 }')
  if [ -e "$caddyfile" ] && [ "$(head -1 "$caddyfile")" != "$mark" ] &&
     [ "$(md5sum <"$caddyfile" | cut -d' ' -f1)" != "$shipped" ]; then
    if ! grep -Fq 'reverse_proxy 127.0.0.1:7443' "$caddyfile"; then
      echo "Caddy already serves something here, so its settings were left alone. Add this to" >&2
      echo "$caddyfile, then run setup again:" >&2
      echo >&2
      site "$address" "$own" >&2
      exit 1
    fi
    return 0
  fi
  {
    echo "$mark"
    # When the server is down, Caddy would write callers' addresses and what
    # they asked for in its log.
    printf '{\n\tlog {\n\t\texclude http.log.error\n\t}\n}\n\n'
    site "$address" "$own"
  } >"$caddyfile.new"
  caddy validate --adapter caddyfile --config "$caddyfile.new" >/dev/null 2>&1 ||
    die "Caddy doesn't accept $caddyfile.new"
  mv "$caddyfile.new" "$caddyfile"
}

setup() {
  address= name=Home own=
  while [ $# -gt 0 ]; do
    case $1 in
      --address) [ $# -gt 1 ] || die "--address needs a value"; address=$2; shift;;
      --name) [ $# -gt 1 ] || die "--name needs a value"; name=$2; shift;;
      --own-certificate) own=yes;;
      --public-certificate) own=no;;
      *) die "setup doesn't know $1. See vaultserver help";;
    esac
    shift
  done
  [ "$(id -u)" = 0 ] || die "setup changes this computer's services, so run it with sudo"

  if [ -z "$address" ]; then
    [ -t 0 ] || die "give the address: vaultserver setup --address NAME"
    here=$(hostname -I 2>/dev/null | cut -d' ' -f1)
    cat >&2 <<END
Which address will people's computers and phones use for this server?

  - A name, such as vault.example.com, works from anywhere that can reach it.
  - A number, such as ${here:-192.168.1.5}, works on your own network. Set your router
    to always give this computer the same one.

END
    ask "Address:" "${here:-}"
    address=$answer
  fi
  address=${address#https://}
  address=$(echo "${address%%/}" | tr '[:upper:]' '[:lower:]')
  echo "$address" | grep -Eq '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?$' ||
    die "\"$address\" isn't a name or number, such as vault.example.com or 192.168.1.5"
  host=${address%:*}
  is_ip "$host" || getent ahosts "$host" >/dev/null ||
    die "$host leads nowhere yet. Add the name where you manage it, or use this computer's number"

  if is_private "$host"; then
    [ "$own" != no ] || die "no public authority gives a certificate for $host. Leave out --public-certificate"
    own=yes
  elif [ -z "$own" ]; then
    [ -t 0 ] || die "add --public-certificate if the internet can reach $host, or --own-certificate"
    cat >&2 <<END

Can the internet reach $host, on ports 80 and 443?

  - If so, Caddy gets a certificate from Let's Encrypt and renews it. That accepts
    their terms, and puts the name in public lists.
  - If not, for example behind a VPN, the server makes its own. Vault's apps trust
    that one and no other.

END
    ask "Reachable from the internet?" "yes"
    case $answer in [Yy]*) own=no;; *) own=yes;; esac
  fi

  echo "Preparing the database..." >&2
  database
  if [ "$own" = yes ]; then
    certificate
    run "$lib/vaultserver" setup --address "https://$address" --name "$name" --certificate "$etc/certificate.pem"
  else
    run "$lib/vaultserver" setup --address "https://$address" --name "$name"
  fi
  proxy
  echo "Starting the server..." >&2
  systemctl enable --quiet vaultserver.service vaultserver-nightly.timer caddy.service
  systemctl restart vaultserver.service vaultserver-nightly.timer
  systemctl reload-or-restart caddy.service

  # A public certificate can take a minute. Whether it's right is for doctor.
  tries=0
  until curl -ksf --max-time 5 -o /dev/null "https://$address/v1/server"; do
    tries=$((tries + 1))
    [ $tries -lt 60 ] || break
    [ $tries != 5 ] || echo "Waiting for https://$address to answer..." >&2
    sleep 1
  done
  run "$lib/vaultserver" nightly >/dev/null || die "the first backup failed"
  echo >&2
  if ! run "$lib/vaultserver" doctor; then
    echo >&2
    die "fix that, then run setup again. Nothing is lost by running it twice"
  fi
  if run "$lib/vaultserver" users | grep -q '^Nobody has joined'; then
    echo
    echo "Here is the first invitation. For more, run: sudo vaultserver invite"
    run "$lib/vaultserver" invite
  fi
}

case ${1:-help} in
  help|--help|-h)
    "$lib/vaultserver" help | sed \
      -e 's|--address https://NAME \[--name NAME\] \[--certificate FILE\]|[--address NAME] [--name NAME]|' \
      -e 's|Prepare the database, or change the address. Give the|Set everything up, or change the address. It asks|' \
      -e "s|certificate if it's the server's own|for what you leave out|"
    exit;;
esac
settings
if [ "$1" = setup ]; then
  shift
  setup "$@"
  exit
fi
[ "$(id -u)" = 0 ] || [ "$(id -un)" = "$user" ] || die "run it with sudo"
run "$lib/vaultserver" "$@"
