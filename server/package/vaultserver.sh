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
    # From a folder it can read: whoever runs sudo may be in their own.
    HOME=/var/lib/vaultserver env -C /var/lib/vaultserver setpriv --reuid "$user" --regid "$user" --init-groups --no-new-privs -- "$@"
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

# In a container this is the server's own user already, the proxy and database are
# next door, and compose.yaml has the answers.
container_setup() {
  own=yes etc=$etc/own caddyfile=/etc/vault-proxy/Caddyfile page=${VAULT_PAGE_ADDRESS:-none}
  [ "${VAULT_CERTIFICATE:-own}" != public ] || own=no
  address_of "$VAULT_ADDRESS"
  address=$given server=$host
  ! is_private "$host" || [ "$own" = yes ] ||
    die "no public authority gives a certificate for $host. Leave out VAULT_CERTIFICATE=public"
  if [ "$page" != none ]; then
    address_of "$page"
    page=$given
    ! is_private "$host" || die "the internet can't reach $host, so it's no address for the page"
    [ "$host" != "$server" ] || die "the page needs another name than the server's"
    host=$server
  fi
  set -- --address "https://$address" --name "${VAULT_NAME:-Home}"
  case $page in none) set -- "$@" --page-address none;; *) set -- "$@" --page-address "https://$page";; esac
  if [ "$own" = yes ]; then
    certificate
    set -- "$@" --certificate "$etc/certificate.pem"
  fi
  "$lib/vaultserver" setup "$@"
  [ "$page" != none ] || page=
  caddy_settings >"$caddyfile.new"
  # The proxy reads it again only if it changed.
  if cmp -s "$caddyfile.new" "$caddyfile"; then rm "$caddyfile.new"; else mv "$caddyfile.new" "$caddyfile"; fi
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
  [ -n "${VAULTSERVER_CONTAINER:-}" ] || chgrp caddy "$etc/key.new"
  chmod 640 "$etc/key.new"
  chmod 644 "$etc/certificate.new"
  mv "$etc/key.new" "$etc/key.pem"
  mv "$etc/certificate.new" "$etc/certificate.pem"
}

# The page for Send to computer, when it has an address of its own, is all that
# the internet gets. Both names can lead to one computer, and anyone can ask it
# for the other one. So that one then answers only private networks: those at
# home, and what VPNs such as WireGuard and Tailscale use.
sites() {
  echo "$address {"
  [ "$own" = no ] || printf '\ttls %s %s\n' "$etc/certificate.pem" "$etc/key.pem"
  [ -z "$page" ] || printf '\t@outside not remote_ip private_ranges 100.64.0.0/10\n\tabort @outside\n'
  printf '\treverse_proxy 127.0.0.1:7443\n}\n'
  [ -n "$page" ] || return 0
  cat <<END

$page {
	@page {
		method GET HEAD
		path /get /get/*
	}
	@relay {
		method POST
		path /v1/sends /v1/sends/*
	}
	handle @page {
		reverse_proxy 127.0.0.1:7443
	}
	handle @relay {
		reverse_proxy 127.0.0.1:7443
	}
	handle {
		respond 404
	}
}
END
}

# Tidy an address, and stop if it isn't one. The answer is in $given.
address_of() {
  given=${1#https://}
  given=$(echo "${given%%/}" | tr '[:upper:]' '[:lower:]')
  echo "$given" | grep -Eq '^[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]{1,5})?$' ||
    die "\"$given\" isn't a name or number, such as vault.example.com or 192.168.1.5"
  host=${given%:*}
  is_ip "$host" || getent ahosts "$host" >/dev/null ||
    die "$host leads nowhere yet. Add the name where you manage it, or use this computer's number"
}

caddy_settings() {
  echo "$mark"
  # When the server is down, Caddy would write callers' addresses and what
  # they asked for in its log.
  printf '{\n\tlog {\n\t\texclude http.log.error\n\t}\n'
  # Devices don't name a number they call, and behind a router or in a container
  # Caddy can't tell it from where the call came in.
  ! is_ip "$host" || printf '\tdefault_sni %s\n' "$host"
  printf '}\n\n'
  sites
}

proxy() {
  # What Debian ships, or what this wrote before, may be replaced. Nothing else.
  shipped=$(dpkg-query -W -f='${Conffiles}\n' caddy 2>/dev/null | awk -v f="$caddyfile" '$1 == f { print $2 }')
  if [ -e "$caddyfile" ] && [ "$(head -1 "$caddyfile")" != "$mark" ] &&
     [ "$(md5sum <"$caddyfile" | cut -d' ' -f1)" != "$shipped" ]; then
    if ! grep -Fq 'reverse_proxy 127.0.0.1:7443' "$caddyfile" ||
       { [ -n "$page" ] && ! grep -Fq "$page" "$caddyfile"; }; then
      echo "Caddy already serves something here, so its settings were left alone. Add this to" >&2
      echo "$caddyfile, then run setup again:" >&2
      echo >&2
      sites >&2
      exit 1
    fi
    return 0
  fi
  caddy_settings >"$caddyfile.new"
  caddy validate --adapter caddyfile --config "$caddyfile.new" >/dev/null 2>&1 ||
    die "Caddy doesn't accept $caddyfile.new"
  mv "$caddyfile.new" "$caddyfile"
}

setup() {
  address= name=Home own= page=keep
  while [ $# -gt 0 ]; do
    case $1 in
      --address) [ $# -gt 1 ] || die "--address needs a value"; address=$2; shift;;
      --name) [ $# -gt 1 ] || die "--name needs a value"; name=$2; shift;;
      --page-address) [ $# -gt 1 ] || die "--page-address needs a value"; page=$2; shift;;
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
  address_of "$address"
  address=$given server=$host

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

  # The page can only be offered where it's installed.
  if [ "$page" = keep ] && [ "$own" = yes ] && [ -t 0 ] && [ -d "$lib/get" ]; then
    cat >&2 <<END

Send to computer shows a password on a computer that isn't yours, on this server's own
page. The internet has to reach that page. The rest of the server can stay where it is.

  - To use it from anywhere, give the page a name of its own, such as send.example.com,
    that leads here on ports 80 and 443. It gets a certificate from Let's Encrypt. That
    accepts their terms, and puts the name in public lists.
  - If not, leave this empty. You can do it later.

END
    ask "The page's name:" ""
    [ -z "$answer" ] || page=$answer
  fi
  case $page in
    keep|none) ;;
    *)
      address_of "$page"
      page=$given
      ! is_private "$host" || die "the internet can't reach $host, so it's no address for the page"
      [ "$host" != "$server" ] || die "the page needs another name than the server's"
      host=$server;;
  esac

  echo "Preparing the database..." >&2
  database
  set -- --address "https://$address" --name "$name"
  case $page in
    keep) ;;
    none) set -- "$@" --page-address none;;
    *) set -- "$@" --page-address "https://$page";;
  esac
  if [ "$own" = yes ]; then
    certificate
    set -- "$@" --certificate "$etc/certificate.pem"
  fi
  run "$lib/vaultserver" setup "$@"
  page=$(run "$lib/vaultserver" page-address)
  page=${page#https://}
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
      -e "s|certificate if it's the server's own|for what you leave out|" \
      -e 's|--page-address https://NAME|--page-address NAME|'
    exit;;
esac
settings
if [ -n "${VAULTSERVER_CONTAINER:-}" ]; then
  case $1 in
    setup) die "in a container, change the settings in .env and run: docker compose up -d";;
    container-setup) container_setup; exit;;
  esac
fi
if [ "$1" = setup ]; then
  shift
  setup "$@"
  exit
fi
[ "$(id -u)" = 0 ] || [ "$(id -un)" = "$user" ] || die "run it with sudo"

# The server's own user can't reach files in people's folders, so root carries
# them. They're encrypted, but nobody else needs them.
if [ "$(id -u)" = 0 ] && [ $# -gt 1 ]; then
  case $1 in backup|restore) carry=$(run mktemp -d /var/lib/vaultserver/carry.XXXXXX)
    trap 'rm -rf "${carry:?}"' EXIT;; esac
  case $1 in
    backup)
      to=$2
      [ -d "$to" ] || die "there is no folder $to"
      run "$lib/vaultserver" backup "$carry" >/dev/null
      for f in "$carry"/*; do
        new=$to/$(basename "$f")
        [ ! -e "$new" ] && [ ! -L "$new" ] || die "$new is already there"
        cp "$f" "$new"
        chmod 600 "$new"
        chown "${SUDO_UID:-0}:${SUDO_GID:-0}" "$new"
        echo "Backed up to $new"
      done
      exit;;
    restore)
      shift
      n=$#
      while [ "$n" -gt 0 ]; do
        case $1 in
          -*) set -- "$@" "$1";;
          *)
            [ -f "$1" ] || die "there is no file $1"
            into=$carry/$(basename "$1")
            cp "$1" "$into"
            chown "$user:$user" "$into"
            set -- "$@" "$into";;
        esac
        shift
        n=$((n - 1))
      done
      run "$lib/vaultserver" restore "$@"
      exit;;
  esac
fi
run "$lib/vaultserver" "$@"
