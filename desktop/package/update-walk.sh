#!/bin/bash
# Does an installed Vault find, check and put in place the next version, and open
# again by itself? And does it refuse one that was changed on the way?
#   update-walk.sh FOLDER [PICTURES]    FOLDER is what update-test.sh made
# GNUSTEP_HOME keeps it out of the settings of whoever runs this.
# The versions come from a server on this machine only. Needs Xvfb, xdotool,
# python3, a window manager in $WM and the vault command. Invented data only.
set -u
here=$(cd "$(dirname "$0")" && pwd); made=$(cd "$1" && pwd); out=${2:-}; vault=${VAULT:-$here/../../target/release/vault}
h=$(mktemp -d /tmp/vu.XXXX); mkdir -m 700 "$h/run"; mkdir "$h/apps" "$h/tmp" "$h/web"; bad=0
trap 'kill $(running) $(jobs -p) 2>/dev/null; sleep 1; rm -rf -- "$h"' EXIT
say() { if [[ $1 == 0 ]]; then echo "ok   $2"; else echo "FAIL $2"; bad=1; fi; }
shot() { [[ -z $out ]] || import -window root "$out/$1.png"; }
sum() { sha256sum "$1" | cut -d' ' -f1; }
asked() { grep -c "GET /$1" "$h/web.log"; }
soon() { local n=$1; shift; for ((; n > 0; n--)); do "$@" && return; sleep 0.5; done; return 1; }

new=$(cd "$made" && ls *0.0.2*.AppImage); cp "$made"/*0.0.1*.AppImage "$h/apps/Vault.AppImage"; first=$(sum "$h/apps/Vault.AppImage")
printf 'pp\npp\n' | VAULT_FILE=$h/v.db "$vault" start >/dev/null 2>&1
printf 'pp\nx\n' | VAULT_FILE=$h/v.db "$vault" add Mail --username anna --password >/dev/null
python3 -u -m http.server 0 --bind 127.0.0.1 --directory "$h/web" >"$h/web.log" 2>&1 &
soon 20 grep -q "port" "$h/web.log"; port=$(sed -n 's/.* port \([0-9]*\).*/\1/p' "$h/web.log")
sed "s#file://[^\"]*/#http://127.0.0.1:$port/#g" "$made/feed.json" >"$h/web/feed.json"
Xvfb -displayfd 5 -screen 0 1100x800x24 5>"$h/display" >/dev/null 2>&1 &
soon 20 test -s "$h/display"; export DISPLAY=:$(cat "$h/display")
[[ -n ${WM:-} ]] && { "$WM" >/dev/null 2>&1 & }

# Its environment can't be read from outside, but where it was unpacked is ours.
running() { pgrep -u "$(id -u)" -f "^$h/tmp/.mount_[^ ]*/Vault( |\$)"; }
is_running() { [[ -n $(running) ]]; }
start() {
  (cd "$h" && exec env -i PATH=/usr/bin:/bin HOME="$h" GNUSTEP_HOME="$h" TMPDIR="$h/tmp" XDG_RUNTIME_DIR="$h/run" DISPLAY="$DISPLAY" VAULT_FILE="$h/v.db" \
    LANG=C.UTF-8 GP_UPDATER_FEED_URL="http://127.0.0.1:$port/feed.json" "$h/apps/Vault.AppImage" >"$h/log" 2>&1) &
  soon 40 is_running
}
unlock() { sleep 3; xdotool type pp; xdotool key Return; sleep 2; }
card() { xdotool key F10; sleep 0.5; xdotool key Left Down Down Down Right Down Down; sleep 0.5; shot "$1-menu"; xdotool key Return; sleep 1; }
press() { xdotool mousemove ${BUTTON:-918 363} click 1; }       # the card's button

# One byte of the file is another one.
cp "$made/$new" "$h/web/$new"; python3 -c "
import sys; f = open(sys.argv[1], 'r+b'); f.seek(1000000); b = f.read(1); f.seek(1000000); f.write(bytes([b[0] ^ 1]))" "$h/web/$new"
start; unlock; sleep 6
[[ $(asked "") == 0 ]]; say $? "it doesn't look for new versions by itself"
card 1; shot 1-card; press; sleep 3; shot 1-found
[[ $(asked feed.json) == 1 ]]; say $? "it looks when it's asked to"
press; got() { [[ $(asked "$new") -gt 0 ]]; }; soon 40 got; sleep 6; shot 1-refused
! grep -q readyToApply "$h/.cache/vault-update/update-state.json" && got; say $? "a file that was changed is fetched, and refused"
[[ $(sum "$h/apps/Vault.AppImage") == "$first" ]]; say $? "and the installed Vault is the same as before"
old=$(running); kill $old; sleep 2

cp "$made/$new" "$h/web/$new"; start; unlock; old=$(running)
card 2; press; sleep 3; press; ready() { grep -q readyToApply "$h/.cache/vault-update/update-state.json" 2>/dev/null; }
soon 60 ready; say $? "the real one is fetched and checked"; sleep 1.5; shot 2-ready
[[ $(sum "$h/apps/Vault.AppImage") == "$first" ]]; say $? "nothing changes before someone presses Restart Vault"
press; again() { local p; p=$(running); [[ -n $p && $p != "$old" ]]; }
soon 60 again; say $? "Vault closes and opens again by itself"
[[ $(sum "$h/apps/Vault.AppImage") == $(sum "$made/$new") ]]; say $? "and it's the new version"
sleep 2; shot 2-again; unlock; shot 2-open
kill $(running); sleep 2                         # one program at a time has the vault
printf 'pp\n' | VAULT_FILE=$h/v.db "$vault" get Mail >/dev/null 2>&1; say $? "the entries are still there"
[[ $bad == 0 ]] && echo "update: all checks passed"
exit $bad
