#!/bin/bash
# Does the app open its list at every scale, with few entries and with about as
# many as fit? Usage: scale.sh [PICTURES]. Needs Xvfb, xdotool and ImageMagick, a
# window manager in $WM, and the app and the vault tool built. Invented data only.
# The scales run side by side, each on a screen of its own.
set -u
here=$(cd "$(dirname "$0")" && pwd); app=${APP:-$here/../Vault.app/Vault}; vault=${VAULT:-$here/../../target/release/vault}
export LD_LIBRARY_PATH=${TRELLIS:-$HOME/git/gnustep-trellis}/obj:${LD_LIBRARY_PATH:-}
home=$(mktemp -d /tmp/vs.XXXX); n=0; pictures=${1:-}
unset WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS
printf 'pp\n' | VAULT_FILE=$home/v.db "$vault" start >/dev/null
for more in 4 6 1 1 1 1; do                    # 11 to 14 is where the list just fits
  for ((i = 0; i < more; i++)); do n=$((n + 1)); printf 'pp\nx\n' | VAULT_FILE=$home/v.db "$vault" add "Entry $n" --username anna --password >/dev/null; done
  cp "$home/v.db" "$home/$n.db"
done
# Is the list there? Its side is greenish, and the locked screen isn't.
listed() {
  local at; at=$(awk -v s="$1" 'BEGIN { printf "1x1+%d+%d", 6*s, 640*s }')
  [[ $(import -window root png:- | convert png:- -trim +repage -crop "$at" +repage -format '%[fx:u.g>u.r+0.01]' info: 2>/dev/null) == 1 ]]
}
one() {
  local scale=$1 h=$home/$1 n app_pid screen wm seen
  mkdir "$h"; mkdir -m 700 "$h/run"
  Xvfb -displayfd 5 -screen 0 2200x1700x24 5>"$h/d" >/dev/null 2>&1 & screen=$!
  until [[ -s $h/d ]]; do sleep 0.1; done
  DISPLAY=:$(cat "$h/d"); export DISPLAY; wm=
  [[ -n ${WM:-} ]] && { "$WM" >/dev/null 2>&1 & wm=$!; }
  for n in 4 10 11 12 13 14; do
    HOME=$h GNUSTEP_HOME=$h XDG_RUNTIME_DIR=$h/run VAULT_FILE=$home/$scale-$n.db "$app" ${THEME:+-GSTheme "$THEME"} -GSScaleFactor "$scale" >"$h/log" 2>&1 & app_pid=$!
    sleep 3; xdotool type pp; xdotool key Return; seen="without a list"
    for _ in $(seq 60); do kill -0 $app_pid 2>/dev/null || break; listed "$scale" && { seen=; break; }; sleep 0.2; done
    sleep 0.5; xdotool key Down Down Up; sleep 0.7
    [[ -n $pictures ]] && import -window root "$pictures/$n-$scale.png"
    if ! kill -0 $app_pid 2>/dev/null; then seen=stopped; elif [[ -z $seen ]] && ! listed "$scale"; then seen="without a list"; fi
    kill $app_pid 2>/dev/null
    if [[ -z $seen ]]; then echo "ok" >>"$home/ran"; else echo "FAIL: it was $seen at $scale with $n entries" | tee -a "$home/bad"; fi
    wait $app_pid 2>/dev/null
  done
  kill $wm $screen 2>/dev/null
}
scales="1 1.1 1.25 1.33 1.5 1.75 2"
for s in $scales; do for n in 4 10 11 12 13 14; do cp "$home/$n.db" "$home/$s-$n.db"; done; done
for s in $scales; do one "$s" & done; wait
bad=0; [[ -e $home/bad || $(wc -l <"$home/ran") != 42 ]] && bad=1
rm -r -- "$home"
[[ $bad == 0 ]] && echo "scale: all checks passed"
exit $bad
