#!/bin/sh
# Make the Debian package from a folder that stage.sh laid out.
# Usage: debian.sh STAGE [FOLDER]. It runs on Debian 13, Ubuntu 24.04 and newer.
set -eu
umask 022
here=$(cd "$(dirname "$0")" && pwd)
stage=$(cd "$1" && pwd)
out=$(mkdir -p "${2:-$here/dist/packages}" && cd "${2:-$here/dist/packages}" && pwd)
version=$(sed -n 's/^version = "\(.*\)"/\1/p' "$here/../../Cargo.toml" | head -1)
version=${VERSION:-$version~git$(git -C "$here" show -s --format=%cd --date=format:%Y%m%d%H%M).$(git -C "$here" rev-parse --short HEAD)}
SOURCE_DATE_EPOCH=$(git -C "$here" show -s --format=%ct)
export SOURCE_DATE_EPOCH
arch=$(dpkg --print-architecture)
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
root=$work/debian/vault-app
lib=$root/usr/lib/vault-app
share=$root/usr/share
mkdir -p "$lib" "$root/usr/bin" "$root/DEBIAN" "$share/applications" "$share/doc/vault-app" \
  "$share/icons/hicolor/256x256/apps" "$share/icons/hicolor/scalable/apps"
cp -r "$stage/app" "$stage/runtime" "$lib/"
cp -r "$stage/metadata/licenses" "$share/doc/vault-app/"
cp "$here/debian/copyright" "$share/doc/vault-app/"
cp "$stage/metadata/icons/vault.png" "$share/icons/hicolor/256x256/apps/io.github.danjboyd.Vault.png"
cp "$here/vault.svg" "$share/icons/hicolor/scalable/apps/io.github.danjboyd.Vault.svg"
cp "$here/debian/io.github.danjboyd.Vault.desktop" "$share/applications/"
install -m 755 "$here/debian/vault-app" "$root/usr/bin/vault-app"
ln -s ../lib/vault-app/app/Vault.app/Resources/vault "$root/usr/bin/vault"

# Everything GNUstep looks for is in one folder, wherever it was built.
{
  echo GNUSTEP_USER_CONFIG_FILE=.GNUstep.conf
  echo GNUSTEP_USER_DEFAULTS_DIR=GNUstep/Defaults
  echo GNUSTEP_USER_DIR_LIBRARY=GNUstep/Library/Vault
  for domain in SYSTEM NETWORK LOCAL; do
    echo "GNUSTEP_${domain}_LIBRARY=/usr/lib/vault-app/runtime/System/Library"
    echo "GNUSTEP_${domain}_LIBRARIES=/usr/lib/vault-app/runtime/System/Library/Libraries"
    echo "GNUSTEP_${domain}_TOOLS=/usr/lib/vault-app/runtime/System/Tools"
  done
} >"$lib/GNUstep.conf"

# Which of the system's libraries it needs, and from which version.
printf 'Source: vault-app\n\nPackage: vault-app\nArchitecture: any\n' >"$work/debian/control"
elves=$(find "$lib" -type f -exec sh -c 'head -c4 "$1" | grep -q ELF' _ {} \; -print)
# shellcheck disable=SC2086 # one argument each
needs=$(cd "$work" && dpkg-shlibdeps -O --ignore-missing-info -l"$lib/runtime/lib" $elves 2>/dev/null |
  sed -n 's/^shlibs:Depends=//p')
# Debian's list asks for a newer one than any function we use came with. It runs
# with Ubuntu 24.04's, which machine-test.sh checks.
needs=$(echo "$needs" | sed 's/libsm6 ([^)]*)/libsm6/')
[ -n "$needs" ] || { echo "debian.sh: dpkg-shlibdeps failed" >&2; exit 1; }
cat >"$root/DEBIAN/control" <<END
Package: vault-app
Version: $version
Architecture: $arch
Maintainer: Vault <noreply@example.invalid>
Section: utils
Priority: optional
Installed-Size: $(du -sk --exclude DEBIAN "$root" | cut -f1)
Depends: $needs
Recommends: xdg-utils, tpm-udev
Suggests: cups-client
Conflicts: vault
Description: Vault password manager
 Keeps passwords encrypted on this computer. It can share and sync them
 through a server of your own, which can't read them.
 .
 It includes the vault command.
END
find "$root" -exec touch -hd "@$SOURCE_DATE_EPOCH" {} +
deb=$out/vault-app_${version}_$arch.deb
dpkg-deb --root-owner-group --build "$root" "$deb" >/dev/null
echo "$deb"
