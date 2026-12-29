#!/bin/bash
# Does the app open its list at every scale, with few entries and with about as
# many as fit? Usage: scale.sh [PICTURES]. Needs Xvfb, xdotool and ImageMagick, a
# window manager in $WM, and the app and the vault tool built. Invented data only.
set -u
here=$(cd "$(dirname "$0")" && pwd); app=${APP:-$here/../Vault.app/Vault}; vault=${VAULT:-$here/../../target/release/vault}
export LD_LIBRARY_PATH=${TRELLIS:-$HOME/git/gnustep-trellis}/obj:${LD_LIBRARY_PATH:-}
home=$(mktemp -d /tmp/vs.XXXX); mkdir -m 700 "$home/run"; export VAULT_FILE=$home/v.db; bad=0; n=0
unset WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS
Xvfb -displayfd 5 -screen 0 2200x1700x24 5>"$home/d" >/dev/null 2>&1 & screen=$!
until [[ -s $home/d ]]; do sleep 0.1; done
export DISPLAY=:$(cat "$home/d"); [[ -n ${WM:-} ]] && "$WM" >/dev/null 2>&1 & wm=$!
printf 'pp\n' | "$vault" start >/dev/null
for more in 4 6 1 1 1 1; do                    # 11 to 14 is where the list just fits
  for ((i = 0; i < more; i++)); do n=$((n + 1)); printf 'pp\nx\n' | "$vault" add "Entry $n" --username anna --password >/dev/null; done
  for scale in 1 1.1 1.25 1.33 1.5 1.75 2; do
    HOME=$home GNUSTEP_HOME=$home XDG_RUNTIME_DIR=$home/run "$app" ${THEME:+-GSTheme "$THEME"} -GSScaleFactor $scale >"$home/log" 2>&1 & one=$!
    sleep 3; xdotool type pp; xdotool key Return; sleep 1.5; xdotool key Down Down Up; sleep 0.5
    [[ -n ${1:-} ]] && import -window root "$1/$n-$scale.png"
    if kill -0 $one 2>/dev/null; then kill $one; else echo "FAIL: it stopped at $scale with $n entries"; bad=1; fi
    wait $one 2>/dev/null
  done
done
kill $wm $screen 2>/dev/null
rm -r -- "$home"
[[ $bad == 0 ]] && echo "scale: all checks passed"
exit $bad
