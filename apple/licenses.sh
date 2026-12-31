#!/bin/sh
# The licences of what's inside the Mac and iPhone apps, as one text:
# licenses.sh TARGET FILE
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
python3 "$root/desktop/package/rust-licenses.py" "$1" "$2.rust"
{
  printf 'Vault\n\n'; cat "$root/LICENSE"
  printf '\n\nThe letters: Cromatica Sans\n\n'; cat "$root/apple/Fonts/OFL.txt"
  printf '\n\nLibraries inside Vault\n\n'; cat "$2.rust"
} >"$2"
rm "$2.rust"
