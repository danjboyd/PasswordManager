#!/bin/sh
# Draw every proposed screen: draw.sh FOLDER [light|dark]. Source GNUstep.sh first,
# and set CROMATICA to the built theme. Needs Xvfb and ImageMagick.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$(mkdir -p "$1" && cd "$1" && pwd)
export CROMATICA_APPEARANCE="${2:-light}"
work=$(mktemp -d)
"$here/screens.py" "$work"
Xvfb -displayfd 5 -screen 0 902x702x24 5>"$work/display" >/dev/null 2>&1 &
screen=$!
trap 'kill $screen; rm -r "$work"' EXIT
sleep 1
export DISPLAY=":$(cat "$work/display")" GNUSTEP_HOME="$work" HOME="$work" XDG_RUNTIME_DIR="$work"
unset WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS
for f in "$work"/${ONLY:-}*.trellis; do
  MOCKUP="$f" "$here/Mockup.app/Mockup" -GSTheme "$CROMATICA" >"$work/log" 2>&1 &
  app=$!
  sleep "${WAIT:-2}"
  import -window root "$out/$(basename "$f" .trellis).png"
  kill $app 2>/dev/null || { echo "$f:"; tail -1 "$work/log"; exit 1; }
  wait $app 2>/dev/null || true
done
