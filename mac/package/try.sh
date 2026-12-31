#!/bin/bash
# Do with the disk image what a person does: open it, drag Vault out, close it,
# start Vault. Then put a newer copy over it. Only for a Mac that's thrown away,
# with no vault on it. Usage: try.sh IMAGE VAULT-COMMAND
set -eu
image=$1; vault=$2; to=/Applications; home=$(mktemp -d)
trap 'hdiutil detach -quiet "$home/disk" 2>/dev/null || true; pkill -x Vault || true' EXIT
[ ! -e "$to/Vault.app" ]
shasum -a 256 "$image"
put() {
  hdiutil attach -quiet -nobrowse -readonly -mountpoint "$home/disk" "$image"
  ls -A "$home/disk"
  [ "$(readlink "$home/disk/Applications")" = /Applications ]
  rm -rf "$to/Vault.app"; ditto "$home/disk/Vault.app" "$to/Vault.app"
  hdiutil detach -quiet "$home/disk"
  codesign --verify --strict --deep "$to/Vault.app"
  # The licences of over a hundred libraries.
  [ "$(wc -c <"$to/Vault.app/Contents/Resources/Licences.txt")" -gt 300000 ]
}
starts() {
  open "$to/Vault.app"; sleep 6
  pgrep -x Vault >/dev/null || { echo "it isn't running"; exit 1; }
  [ "$(ps -o comm= -p "$(pgrep -x Vault)")" = "$to/Vault.app/Contents/MacOS/Vault" ]
  pkill -x Vault; sleep 2
}
put; starts
# After the app is replaced, a vault still opens. The command inside the app only
# runs when the app starts it, so this takes the one that was built beside it.
export VAULT_FILE=$home/Vault.db
printf 'invented passphrase\ninvented passphrase\n' | "$vault" start >/dev/null
printf 'invented passphrase\n' | "$vault" add Mail --username ada >/dev/null
before=$(printf 'invented passphrase\n' | "$vault" get Mail --show)
put; starts
[ "$(printf 'invented passphrase\n' | "$vault" get Mail --show)" = "$before" ]
echo "The disk image works."
