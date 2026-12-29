#!/bin/bash
# Can another program of the same person call an open Vault? Needs Xvfb,
# xdotool, xclip, and GNUstep.sh sourced. VAULT is the command that makes the vault.
set -u; cd "$(dirname "$0")"; trellis=${TRELLIS:-$HOME/git/gnustep-trellis}
app=${APP:-../../Vault.app/Vault} vault=${VAULT:-../../../target/release/vault}
h=$(mktemp -d /tmp/vlt.XXXX); mkdir -m 700 "$h/run"; export VAULT_FILE=$h/v.db bad=0; echo "     in $h"
trap 'kill $(jobs -p) 2>/dev/null' EXIT       # its folder stays in /tmp
say() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; bad=1; fi; }
# shellcheck disable=SC2046
clang $(gnustep-config --objc-flags) -fobjc-arc -Wall -Werror -I../.. -o "$h/door" door.m ../../VTAlone.m $(gnustep-config --gui-libs) || exit 1
export HOME=$h GNUSTEP_HOME=$h XDG_RUNTIME_DIR=$h/run; unset DBUS_SESSION_BUS_ADDRESS WAYLAND_DISPLAY
me="Door$$"
"$h/door" vend "$me" & sleep 1
[ "$("$h/door" call "$me")" = "called 4711" ]; say $? "the test can call an app that isn't closed"
"$h/door" alone "${me}b" & sleep 1
[ "$("$h/door" call "${me}b")" = refused ]; say $? "Vault's lock refuses a call that gets through to it"
printf 'title,username,password\nInvented Shop,anna,Invented-Door-Word\n' >"$h/in.csv"
printf 'invented passphrase\ninvented passphrase\n' | "$vault" start >/dev/null 2>&1
printf 'invented passphrase\n' | "$vault" import "$h/in.csv" >/dev/null
Xvfb -displayfd 9 -screen 0 1100x800x24 9>"$h/display" 2>/dev/null & sleep 1; DISPLAY=:$(cat "$h/display"); export DISPLAY
[ -n "${WM:-}" ] && { "$WM" 2>/dev/null & }
"$(gnustep-config --variable=GNUSTEP_LOCAL_TOOLS)/gpbs" 2>/dev/null; sleep 1       # as left by another GNUstep app
# Parts that don't belong to the installation.
part() {
  mkdir -p "$1"; clang -shared -fPIC $(gnustep-config --objc-flags) -DMARK="\"$h/ran\"" -o "$1/Part" part.m $(gnustep-config --base-libs) || exit 1
  mkdir -p "$1/Resources"; echo '{ NSExecutable = Part; NSPrincipalClass = VaultTestPart; }' >"$1/Info-gnustep.plist"; cp "$1/Info-gnustep.plist" "$1/Resources/"
}
lib=$h/GNUstep/Library; part "$h/Part.bundle"; part "$lib/Themes/Cromatica.theme"
defaults write NSGlobalDomain GSAppKitUserBundles "(\"$h/Part.bundle\")"
ports() { ls /tmp/GNUstepSecure"$(id -u)"/NSMessagePort/names 2>/dev/null | sort; }
ports >"$h/before"
LD_LIBRARY_PATH=$trellis/obj:${LD_LIBRARY_PATH:-} "$app" ${THEME:+-GSTheme "$THEME"} >"$h/log" 2>&1 & p=$!
sleep 3; xdotool type --delay 30 'invented passphrase'; xdotool key Return; sleep 4
title=$(for w in $(xdotool search --pid $p 2>/dev/null); do xdotool getwindowname "$w"; done | sort -u | tr '\n' ' ')
kill -0 $p; say $? "Vault runs ($title)"
[ ! -e "$h/ran" ]; say $? "only parts of its installation are loaded"
for n in Vault VaultCopy1 VaultCopy2; do "$h/door" knock $n; done >"$h/said"
! grep -q "^read" "$h/said"; say $? "nobody reads its entries ($(sort "$h/said" | uniq -c | tr '\n' ' '))"
[ -z "$(ports | comm -13 "$h/before" - | grep "$(printf Vault | base64 | cut -c1-6)")" ]; say $? "it goes by no name"
# The clipboard goes through one more program. Both ways, and quickly.
take() { timeout 5 xclip -selection clipboard -o 2>/dev/null; }
xdotool key ctrl+shift+c; sleep 1
[ "$(take)" = Invented-Door-Word ]; say $? "a password that's copied can be pasted elsewhere"
for word in Shop Bank; do
  printf $word | xclip -selection clipboard >/dev/null 2>&1; xdotool key ctrl+f ctrl+a; xdotool type nothing-like-it; sleep 0.5
  xdotool key ctrl+a ctrl+v; sleep 1; xdotool key ctrl+a ctrl+c; sleep 1
  [ "$(take)" = $word ]; say $? "what was copied elsewhere can be pasted into Vault ($word: $(take))"
done
# What's selected in a window goes to a second clipboard on Linux, for the middle
# button. Nobody asked for that, and nothing takes it away again.
printf elsewhere | xclip -selection primary >/dev/null 2>&1
xdotool key ctrl+f ctrl+a; xdotool type inventedselection
xdotool mousemove ${FIELD:-480 81} click --repeat 2 --delay 80 1; sleep 1
[ "$(timeout 5 xclip -selection primary -o 2>/dev/null)" = elsewhere ]; say $? "selecting text doesn't copy it"
xdotool key ctrl+a BackSpace click 2; sleep 1; xdotool key ctrl+a ctrl+c; sleep 1
[ "$(take)" = elsewhere ]; say $? "the middle button pastes what's selected elsewhere ($(take))"
xdotool key ctrl+a; xdotool type menu-word; xdotool key ctrl+a mousedown 3; sleep 1       # GNUstep's menus are held open
[ -z "${MENU:-}" ] || import -window root "$MENU"
xdotool mousemove_relative -- ${COPY:-20 40}; sleep 0.5; xdotool mouseup 3; sleep 1
[ "$(take)" = menu-word ]; say $? "the right button's menu copies ($(take))"
sleep 31; [ "$(take)" != menu-word ]; say $? "and it's gone after 30 seconds"
# The test's own parts work.
"$h/door" window x 2>/dev/null; [ -e "$h/ran" ]; say $? "the test's own parts work"
if [ -n "${PICTURE:-}" ]; then import -window root "$PICTURE"; fi
kill $p; for _ in $(seq 20); do kill -0 $p 2>/dev/null || break; sleep 0.1; done; ! kill -0 $p 2>/dev/null; say $? "it ends when it's told to"
exit $bad
