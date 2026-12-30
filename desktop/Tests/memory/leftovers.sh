#!/bin/bash
# Use the app as a person would, on a screen of its own, lock it, and look for
# names, sites and passwords in its memory and its files. Invented data only.
#   leftovers.sh            Needs Xvfb, xdotool, xclip and a window manager in $WM.
# Build the core, the command and the app first, and source GNUstep.sh.
set -u; trellis=${TRELLIS:-$HOME/git/gnustep-trellis}
here=$(cd "$(dirname "$0")" && pwd); root=$here/../../..; vault=$root/target/debug/vault
T=$(mktemp -d); mkdir -m 700 "$T/run"
pids=(); finish() { kill "${pids[@]}" 2>/dev/null; rm -rf "$T"; }; trap finish EXIT
words=(Planted-Alpha-7731 "Planted Title Charlie" planted-user-delta planted-echo.test
  "Planted note foxtrot" Planted-Passphrase-golf Planted-Typed-hotel)
slip=Planted-Mistyped-india
turn() { python3 -c "import sys; print(','.join(''.join('%02x' % (b ^ 0x55) for b in s.encode()) for s in sys.argv[1:]))" "$@"; }
# Without the last letters: what keeps text letter by letter may lack them.
turned=$(turn "${words[@]%???}")
gcc -shared -fPIC -O2 -o "$T/scan.so" "$here/scan.c" -ldl
printf 'title,username,password,url,notes\n%s,%s,%s,https://%s,%s\n' \
  "${words[1]}" "${words[2]}" "${words[0]}" "${words[3]}" "${words[4]}" >"$T/in.csv"
export VAULT_FILE=$T/v.db
printf '%s\n%s\n' "${words[5]}" "${words[5]}" | "$vault" start >/dev/null 2>&1
printf '%s\n' "${words[5]}" | "$vault" import "$T/in.csv" >/dev/null 2>&1
rm "$T/in.csv"
code=$(printf '%s\n' "${words[5]}" | "$vault" recovery-code 2>/dev/null | grep -oE '([0-9A-Z]{4}-){7}[0-9A-Z]{4}')
Xvfb -displayfd 5 -screen 0 1100x800x24 5>"$T/display" >/dev/null 2>&1 & pids+=($!)
sleep 1; DISPLAY=:$(cat "$T/display"); export DISPLAY
if [ -n "${WM:-}" ]; then "$WM" >/dev/null 2>&1 & pids+=($!); fi
unset WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS
XDG_RUNTIME_DIR=$T/run GNUSTEP_HOME=$T HOME=$T TMPDIR=$T LD_PRELOAD=$T/scan.so \
  SCAN_WORDS=$turned SCAN_FILE=$T/scan SCAN_EXE=Vault.app/Vault \
  LD_LIBRARY_PATH=$trellis/obj:${LD_LIBRARY_PATH:-} \
  "$root/desktop/Vault.app/Vault" ${THEME:+-GSTheme "$THEME"} >"$T/log" 2>&1 & pids+=($!)
sleep 4
c() { xdotool mousemove "$1" "$2" click 1; sleep 0.6; }
type() { xdotool type --delay 30 "$1"; }
look() { rm -f "$T/scan.out"; touch "$T/scan.go"; for _ in $(seq 100); do [ -f "$T/scan.out" ] && break; sleep 0.2; done
  [ -f "$T/scan.out" ] || { echo "the app isn't there:"; cat "$T/log"; exit 2; }; grep -av '^looked\|^end' "$T/scan.out"; }
bad=0
type "${words[5]}"; xdotool key Return; sleep 3
c 946 245                      # show the password
look | grep -q '^word 0 ' || { echo "FAIL the password isn't found while it's shown: is this looking at all?"; bad=1; }
c 946 245; c 900 445           # hide it, copy it
c 650 198; type "${words[2]}"; xdotool key Return; sleep 0.5
c 650 245; xdotool key Escape; sleep 0.5
c 776 79; type "${words[1]}"; xdotool key Tab; type "${words[2]}"; xdotool key Tab ctrl+a
type "${words[6]}"; sleep 0.5; xdotool key ctrl+Return; sleep 1
xdotool key ctrl+f; type planted-user; sleep 1
for time in first second; do
  xdotool key ctrl+l; sleep 2
  if look; then echo "FAIL something is left after the $time locking"; bad=1; else echo "ok   nothing is left after the $time locking"; fi
  # With the eye, the passphrase is in a plain field.
  type "${words[5]}"; xdotool key Tab space; sleep 0.5; xdotool key Return; sleep 3
done
# A wrong passphrase is often the right one with a slip in it, or that of something else.
turn "$slip" >"$T/scan.words"
# Settings, Locking and passphrase, Change: typed there, shown with the eye, and given up.
xdotool key F10; sleep 0.5; xdotool key Left Down Down Down Right Down Return; sleep 0.8; c 924 250
type "$slip"; xdotool key Tab; type "$slip"; xdotool key Tab; type "$slip"; xdotool key Tab space; sleep 0.5
look | grep -q '^word 0 ' || { echo "FAIL a passphrase isn't found while it's being changed"; bad=1; }
xdotool key Escape; sleep 0.5; xdotool key ctrl+l; sleep 2
if look; then echo "FAIL a passphrase is left from the dialog that changes it"; bad=1; else echo "ok   a passphrase is gone from the dialog that changes it"; fi
for eye in shown "shown and hidden" hidden; do
  type "$slip"
  case $eye in shown) xdotool key Tab space;; *and*) xdotool key Tab space; sleep 0.5; xdotool key Tab space;; esac; sleep 0.5
  look | grep -q '^word 0 ' || { echo "FAIL a wrong passphrase isn't found while it's there ($eye)"; bad=1; }
  xdotool key Return; sleep 5
  if look; then echo "FAIL a wrong passphrase is left ($eye)"; bad=1; else echo "ok   a wrong passphrase is gone ($eye)"; fi
  # Hidden again for the next one.
  if [ "$eye" = shown ]; then xdotool key Tab space; sleep 0.5; fi
done
c 440 517
type "$code"; xdotool key Tab; type "${words[5]}"; xdotool key Tab; type "${words[5]}"; sleep 0.5
turn "$code" >"$T/scan.words"
look | grep -q '^word 0 ' || { echo "FAIL the recovery code isn't found while it's shown"; bad=1; }
xdotool key Return; sleep 5; xdotool key ctrl+l; sleep 2
if look; then echo "FAIL the recovery code is left after locking"; bad=1; else echo "ok   the recovery code is gone"; fi
# A password that Vault made to replace one with. Only the vault knows it.
type "${words[5]}"; xdotool key Return; sleep 3
c 625 245; c 890 341; sleep 0.5; xdotool key ctrl+l; sleep 2
made() { rm -f "$T/out.csv"; printf '%s\n' "${words[5]}" | "$vault" export "$T/out.csv" --yes >/dev/null 2>&1
  python3 -c "import csv,sys; r=list(csv.DictReader(open(sys.argv[1]))); print(*[v for d in r for k,v in d.items() if k.lower()=='password' and v not in sys.argv[2:]])" \
    "$T/out.csv" "${words[0]}" "${words[6]}"; rm -f "$T/out.csv"; }
new=$(made)
[ -n "$new" ] || { echo "FAIL no new password was saved"; bad=1; }
turn "$new" >"$T/scan.words"
if look; then echo "FAIL the password that was made is left after locking"; bad=1; else echo "ok   a password that was made is gone"; fi
# A code from a copied picture, and one from copied text: how to make them has to go.
type "${words[5]}"; xdotool key Return; sleep 3
key=$(printf Planted-Code-juliet7 | base32 | tr -d '=\n')
xdotool key ctrl+shift+t; sleep 1
xclip -selection clipboard -t image/png -i "$here/../code.png"
c 895 421; sleep 1
printf 'otpauth://totp/Planted%%20Text:someone?secret=%s' "$(printf Planted-Code-kilo-99 | base32 | tr -d '=\n')" | xclip -selection clipboard
c 895 263; sleep 1
[ -n "${LOOK:-}" ] && import -window root "$LOOK"
turn Planted-Code-juliet7 "$key" Planted-Code-kilo-99 "$(printf Planted-Code-kilo-99 | base32 | tr -d '=\n')" >"$T/scan.words"
xdotool key ctrl+l; sleep 2
if look; then echo "FAIL how to make a code is left after locking"; bad=1; else echo "ok   how to make a code is gone"; fi
kill "${pids[-1]}"; sleep 1
n=$(printf '%s\n' "${words[5]}" | "$vault" list Planted 2>/dev/null | grep -cE 'Pictured|Planted Text')
[ "$n" = 2 ] || { echo "FAIL $n of 2 codes were brought in"; bad=1; }
for w in "${words[@]}" "$key"; do
  if grep -rlaF -- "$w" "$T"; then echo "FAIL “$w” is in a file"; bad=1; fi
done
[ $bad = 0 ] && echo "ok   nothing is in the files"
exit $bad
