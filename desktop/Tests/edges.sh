#!/bin/bash
# Is every field and button whole at every scale? One that sticks out of its row
# by a part of a point loses its edge. Usage: edges.sh. Needs what keys/keys.py
# needs, and runs the scales side by side. Invented data only.
set -u
here=$(cd "$(dirname "$0")" && pwd); app=${APP:-$here/../Vault.app/Vault}; T=${TRELLIS:-$HOME/git/gnustep-trellis}
export LD_LIBRARY_PATH=$T/obj:${LD_LIBRARY_PATH:-}
home=$(mktemp -d /tmp/vs.XXXX); unset WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS
# shellcheck disable=SC2046
clang $(gnustep-config --objc-flags | sed 's/-MMD//;s/-MP//') -fobjc-arc -shared -fPIC "-I$T/Source/View" "-I$T/Source/Engine" \
  "$here/keys/probe.m" -o "$home/probe.so" 2>/dev/null || exit 1
one() {
  local scale=$1 h=$home/$1 screen wm='' app_pid
  mkdir "$h"; mkdir -m 700 "$h/run"
  Xvfb -displayfd 5 -screen 0 2200x1700x24 5>"$h/d" >/dev/null 2>&1 & screen=$!
  until [[ -s $h/d ]]; do sleep 0.1; done
  DISPLAY=:$(cat "$h/d"); export DISPLAY
  [[ -n ${WM:-} ]] && { "$WM" >/dev/null 2>&1 & wm=$!; }
  HOME=$h GNUSTEP_HOME=$h XDG_RUNTIME_DIR=$h/run VAULT_FILE=$h/v.db PROBE_FILE=$h/probe LD_PRELOAD=$home/probe.so \
    "$app" ${THEME:+-GSTheme "$THEME"} -GSScaleFactor "$scale" >"$h/log" 2>&1 & app_pid=$!
  look() {
    sleep 1; rm -f "$h/probe.out"; : >"$h/probe.go"
    for _ in $(seq 100); do [[ -e $h/probe.out ]] && break; sleep 0.1; done
    python3 - "$h/probe.out" "$scale" "$1" "$2" <<'P' || echo "$scale" >>"$home/bad"
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except OSError:
    sys.exit(f"FAIL {sys.argv[2]}, {sys.argv[3]}: the app doesn't answer")
if not any(sys.argv[4] in w for w in d["words"]):
    sys.exit(f"FAIL {sys.argv[2]}: this isn't {sys.argv[3]}: {d['words'][:6]}")
if d["cut"]:
    sys.exit(f"FAIL {sys.argv[2]}, {sys.argv[3]}: cut off: " + "; ".join(d["cut"]))
P
    echo "$scale" >>"$home/ran"
  }
  sleep 4; look "the first screen" "Your passwords, on your computer"
  xdotool key Return; look "choosing a passphrase" "Choose a passphrase"
  xdotool type "plum teal saffron"; xdotool key Tab; xdotool type "plum teal saffron"; xdotool key Return; sleep 4; look "the ways back" "In case something goes wrong"
  xdotool key Tab Tab Return; look "the empty list" "No passwords yet"
  xdotool key ctrl+n; look "a new password" "Sign-in name"
  xdotool key ctrl+shift+t; look "the codes" "One-time codes"
  xdotool key ctrl+l; look "the locked screen" "Vault is locked"
  kill $app_pid $wm $screen 2>/dev/null
}
for s in 1 1.1 1.25 1.33 1.5 1.75 2; do one "$s" & done; wait
bad=0; [[ -e $home/bad || $(wc -l <"$home/ran") != 49 ]] && bad=1
rm -r -- "$home"
[[ $bad == 0 ]] && echo "edges: nothing is cut off"
exit $bad
