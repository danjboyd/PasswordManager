#!/bin/bash
# Try an installer on a clean Debian or Ubuntu machine, as a user would, with a
# screen of its own. Usage: machine-test.sh PACKAGE [FOLDER FOR PICTURES]
# PACKAGE is the .deb or the .AppImage. It installs tools on the machine, so use
# one that you can throw away.
set -euo pipefail
file=$(realpath "$1") out=$(mkdir -p "${2:-pictures}" && realpath "${2:-pictures}")
sudo apt-get update -q >/dev/null
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
  xvfb openbox xdotool imagemagick x11-utils x11-xserver-utils >/dev/null 2>&1
case $file in
*.deb)
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$file" >"$out/log" 2>&1 ||
    { cat "$out/log"; echo "FAIL: it doesn't install"; exit 1; }
  app=(vault-app)
  vault --help >/dev/null || { echo "FAIL: the vault command"; exit 1; } ;;
*)
  # What an AppImage needs a desktop to have already.
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
    libfontconfig1 libfreetype6 libsm6 libx11-6 zlib1g fuse3 >/dev/null 2>&1
  chmod +x "$file"
  app=("$file") ;;
esac
[[ -z $(command -v gnustep-config) ]] || { echo "FAIL: this machine has a GNUstep"; exit 1; }
export HOME; HOME=$(mktemp -d); mkdir -m 700 "$HOME/run"
export XDG_RUNTIME_DIR=$HOME/run XDG_DATA_HOME=$HOME/data GNUSTEP_HOME=$HOME DISPLAY=:77
Xvfb :77 -screen 0 1100x800x24 >/dev/null 2>&1 & x=$!
trap 'kill $x' EXIT
sleep 1; openbox >/dev/null 2>&1 & sleep 1
start=$(date +%s%N)
"${app[@]}" >"$out/log" 2>&1 & pid=$!
for _ in $(seq 100); do xdotool search --name '^Vault$' >/dev/null 2>&1 && break; sleep 0.1; done
xdotool search --name '^Vault$' >/dev/null || { cat "$out/log"; echo "FAIL: no window"; exit 1; }
echo "its window was there after $((($(date +%s%N) - start) / 1000000)) ms"
sleep 3; shot() { import -window root "$out/$1.png"; }
key() { xdotool key "$@"; sleep 0.5; }
type() { xdotool type --delay 30 "$1"; sleep 0.3; }
shot 1-start
key Return; sleep 1; type 'an invented passphrase'; key Tab; type 'an invented passphrase'; shot 2-passphrase
key Return; sleep 5; shot 3-recovery
f=$XDG_DATA_HOME/Vault/Vault.db
[[ -s $f ]] || { echo "FAIL: no vault was made"; exit 1; }
[[ $(stat -c %a "$f") == 600 ]] || { echo "FAIL: others can read $f"; exit 1; }
kill -0 "$pid" 2>/dev/null || { cat "$out/log"; echo "FAIL: it stopped"; exit 1; }
# None of its libraries came from somewhere they shouldn't.
main=$(pgrep -n -x Vault)
if sudo cat "/proc/$main/maps" | grep -E "gnustep|Cromatica|Trellis" | grep -v -E '/usr/lib/vault-app/|/tmp/\.mount_|/appimage_extracted' ; then
  echo "FAIL: libraries from elsewhere"; exit 1
fi
echo "memory: $(awk '/VmRSS/ { print int($2 / 1024) " MB" }' "/proc/$main/status")"
kill "$main"; sleep 1
if [[ $file == *.deb ]]; then
  sudo apt-get remove -y -q vault-app >/dev/null 2>&1
  [[ ! -e /usr/lib/vault-app ]] || { echo "FAIL: removing left files"; exit 1; }
  [[ -f $f ]] || { echo "FAIL: removing took the vault"; exit 1; }
fi
echo "ok: $(basename "$file") on $(. /etc/os-release; echo "$PRETTY_NAME")"
