#!/bin/sh
# Make the Debian package: build.sh [FOLDER]. Build the server first. The package
# runs on this release of Debian or Ubuntu and newer ones, not on older ones.
set -eu
umask 022
here=$(cd "$(dirname "$0")/.." && pwd)
server=$(dirname "$here")
[ -f "$server/get/page.wasm" ] || { echo "build.sh: make -C server page first" >&2; exit 1; }
out=$(mkdir -p "${1:-$server/build}" && cd "${1:-$server/build}" && pwd)
version=$(sed -n 's/^version = "\(.*\)"/\1/p' "$server/../Cargo.toml" | head -1)
version=${VERSION:-$version~git$(git -C "$server" show -s --format=%cd --date=format:%Y%m%d%H%M).$(git -C "$server" rev-parse --short HEAD)}
SOURCE_DATE_EPOCH=$(git -C "$server" show -s --format=%ct)
export SOURCE_DATE_EPOCH
arch=$(dpkg --print-architecture)
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
root=$work/debian/vaultserver
lib=$root/usr/lib/vaultserver
mkdir -p "$lib/lib" "$lib/config" "$root/usr/bin" "$root/usr/lib/systemd/system" \
  "$root/etc/vaultserver" "$root/usr/share/doc/vaultserver" "$root/DEBIAN"

# --strip-debug keeps the names that a report of a crash needs.
strip --strip-debug -o "$lib/vaultserver" "$server/build/vaultserver"
cp -r "$server/db" "$lib/"
cp "$server/config/app.plist" "$lib/config/"
cp -r "$server/get" "$lib/"
install -m 755 "$here/vaultserver.sh" "$root/usr/bin/vaultserver"
install -m 640 "$here/environment" "$root/etc/vaultserver/environment"
cp "$here"/systemd/* "$root/usr/lib/systemd/system/"

# The patched GNUstep libraries, which Debian doesn't have.
ldd "$server/build/vaultserver" | awk '$3 !~ "^/(usr/)?lib" && $3 ~ "^/" { print $1, $3 }' |
while read -r name path; do
  strip --strip-debug -o "$lib/lib/$name" "$path"
  case $name in libgnustep-base.*) echo "$(dirname "$path")/gnustep-base" >"$work/resources";; esac
done
[ -s "$work/resources" ] || { echo "build.sh: source GNUstep.sh first" >&2; exit 1; }
cp -rL "$(cat "$work/resources")" "$lib/lib/"
# Everything GNUstep looks for is in one folder, wherever it was built.
cat >"$lib/GNUstep.conf" <<END
GNUSTEP_USER_CONFIG_FILE=.GNUstep.conf
GNUSTEP_USER_DEFAULTS_DIR=GNUstep/Defaults
END
for domain in SYSTEM NETWORK LOCAL; do
  echo "GNUSTEP_${domain}_LIBRARY=/usr/lib/vaultserver" >>"$lib/GNUstep.conf"
  echo "GNUSTEP_${domain}_LIBRARIES=/usr/lib/vaultserver/lib" >>"$lib/GNUstep.conf"
done

cp "$here/debian/copyright" "$root/usr/share/doc/vaultserver/"
for f in postinst prerm postrm; do install -m 755 "$here/debian/$f" "$root/DEBIAN/$f"; done
echo /etc/vaultserver/environment >"$root/DEBIAN/conffiles"

# Which of the system's libraries it needs, and from which version.
printf 'Source: vaultserver\n\nPackage: vaultserver\nArchitecture: any\n' >"$work/debian/control"
needs=$(cd "$work" && dpkg-shlibdeps -O --ignore-missing-info -l"$lib/lib" "$lib/vaultserver" "$lib"/lib/*.so* 2>/dev/null |
  sed -n 's/^shlibs:Depends=//p')
[ -n "$needs" ] || { echo "build.sh: dpkg-shlibdeps failed" >&2; exit 1; }
cat >"$root/DEBIAN/control" <<END
Package: vaultserver
Version: $version
Architecture: $arch
Maintainer: Vault <noreply@example.invalid>
Section: net
Priority: optional
Installed-Size: $(du -sk --exclude DEBIAN "$root" | cut -f1)
Depends: $needs, libpq5, postgresql, postgresql-client, caddy, openssl, curl, passwd, util-linux
Description: sync server for the Vault password manager
 Keeps the vaults of a household or company in step across their devices, and
 backed up. Entries reach it encrypted, and it has no key to open them.
 .
 After installing, run: sudo vaultserver setup
END
find "$root" -exec touch -hd "@$SOURCE_DATE_EPOCH" {} +
deb=$out/vaultserver_${version}_$arch.deb
dpkg-deb --root-owner-group --build "$root" "$deb" >/dev/null
echo "$deb"
