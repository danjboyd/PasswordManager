#!/bin/bash
# At every scale: is a screen that is drawn again each second still like it was
# at first, is the whole of a letter in the search field seen, and does a chosen
# row keep its name? Usage: drawn.sh [PICTURES]. Needs what scale.sh needs. Invented data only. LOSE=2
# leaves out the first two presses, as if they got lost.
set -u
here=$(cd "$(dirname "$0")" && pwd); app=${APP:-$here/../Vault.app/Vault}; vault=${VAULT:-$here/../../target/release/vault}
export LD_LIBRARY_PATH=${TRELLIS:-$HOME/git/gnustep-trellis}/obj:${LD_LIBRARY_PATH:-}
all=$(mktemp -d /tmp/vs.XXXX); export VAULT_FILE=$all/v.db; unset WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS
printf 'pp\n' | "$vault" start >/dev/null; cp "$VAULT_FILE" "$all/empty.db"
printf 'title,username,password,otpauth\n' >"$all/in.csv"
for i in {11..24}; do echo "Entry $i,anna,x,JBSWY3DPEHPK3PXP$(tr 1-4 A-D <<<"$i")"; done >>"$all/in.csv"
printf 'pp\n' | "$vault" import "$all/in.csv" >/dev/null || exit 1

one() {
  local s=$1 h=$all/$1 d
  mkdir -p "$h"; mkdir -m 700 "$h/run"; cp "$VAULT_FILE" "$h/v.db"
  Xvfb -displayfd 5 -screen 0 1900x1500x24 5>"$h/d" >/dev/null 2>&1 & local screen=$!
  until [[ -s $h/d ]]; do sleep 0.1; done
  d=:$(cat "$h/d"); export DISPLAY=$d
  "$WM" >/dev/null 2>&1 & local wm=$!
  HOME=$h GNUSTEP_HOME=$h XDG_RUNTIME_DIR=$h/run VAULT_FILE=$h/v.db "$app" ${THEME:+-GSTheme "$THEME"} -GSScaleFactor "$s" >"$h/log" 2>&1 & local a=$!
  sleep 5; xdotool type pp; xdotool key Return; sleep 3; xdotool mousemove 1890 1490
  # A key can get lost while the computer is busy. The codes end in arrows, down
  # to the foot of the window. An entry has icons there too, but not so far down.
  for d in 1 2 3 4 5 6 7 8; do
    [[ ${LOSE:-0} -ge $d ]] || xdotool key ctrl+shift+t; sleep 1.5; import -window root "$h/first.png"
    part "$h/first.png" "$s" 826 460 34 150 "$h/there.png"
    [[ $(convert "$h/there.png" -format %k info:) -gt 4 ]] && break
  done
  import -window root "$h/first.png"; sleep 9; import -window root "$h/then.png"
  xdotool type ppp; sleep 2; import -window root "$h/typed.png"
  # The first entry of an empty vault: the list has no scroll bar, so what's
  # beside it is drawn right up to its chosen row.
  kill $a; cp "$all/empty.db" "$h/v.db"
  HOME=$h GNUSTEP_HOME=$h XDG_RUNTIME_DIR=$h/run VAULT_FILE=$h/v.db "$app" ${THEME:+-GSTheme "$THEME"} -GSScaleFactor "$s" >>"$h/log" 2>&1 & a=$!
  sleep 5; xdotool type pp; xdotool key Return; sleep 3; xdotool key ctrl+n; sleep 3; import -window root "$h/new.png"
  kill $a $wm $screen
}
# part PICTURE SCALE X Y WIDE HIGH, in points of the window
part() {
  local g; g=$(awk -v s="$2" -v x="$3" -v y="$4" -v w="$5" -v h="$6" 'BEGIN { printf "%dx%d+%d+%d", w*s, h*s, x*s, y*s }')
  convert "$1" -trim +repage -crop "$g" +repage "${@:7}"
}
bad=0 scales="1 1.1 1.25 1.33 1.5 1.75 2"
say() { if [[ $1 == 0 ]]; then echo "ok   $2"; else echo "FAIL $2"; bad=1; fi; }
# Half at a time: the pictures are taken by the clock.
for some in "1 1.25 1.5 2" "1.1 1.33 1.75"; do for s in $some; do one "$s" & done 2>/dev/null; wait; done
for s in $scales; do
  h=$all/$s
  # The names, and the arrows at the end of each row. Codes and seconds change.
  for p in "names 480 140" "arrows 826 34"; do
    read -r what x wide <<<"$p"
    for t in first then; do part "$h/$t.png" "$s" "$x" 130 "$wide" 480 "$h/$what-$t.png"; done
    [[ $(convert "$h/$what-first.png" -format %k info:) -gt 4 ]]; say $? "$s: there are $what"
    n=$(compare -metric AE "$h/$what-first.png" "$h/$what-then.png" null: 2>&1); [[ $n == 0 ]]; say $? "$s: the $what are drawn like at first ($n dots differ)"
  done
  # Only the first letter: the text cursor blinks after the last. As high as a
  # letter, or it's something else that was measured.
  part "$h/typed.png" "$s" 371 16 10 28 -colorspace Gray -threshold 50% -trim +repage "$h/p.png"
  tall=$(convert "$h/p.png" -format %h info:); [[ $s == 1 ]] && base=$tall
  awk -v t="$tall" -v b="$base" -v s="$s" 'BEGIN { exit !(t >= b * s - 1.5 && b >= 8 && b <= 16) }'; say $? "$s: a typed p is seen to its foot ($tall dots high, $base at 1)"
  # Light letters on the chosen row, the only dark one in the list.
  part "$h/new.png" "$s" 56 62 180 420 "$h/list.png"
  read -r dark light < <(convert "$h/list.png" -depth 8 txt:- | awk -F'[(,)]' 'NR > 1 { if ($3 < 60 && $4 > 60 && $4 < 130 && $5 > 70) d++; else if ($3 > 235 && $4 > 235 && $5 > 215) l++ } END { print d + 0, l + 0 }')
  awk -v d="$dark" -v l="$light" -v s="$s" 'BEGIN { exit !(d > 3000 * s * s && l > 60 * s) }'; say $? "$s: the chosen row shows its name ($light light dots on $dark dark ones)"
done
[[ -n ${1:-} ]] && for s in $scales; do for t in first then typed new; do cp "$all/$s/$t.png" "$1/$s-$t.png"; done; done
if [[ $bad == 0 ]]; then rm -r -- "$all"; else echo "The pictures are in $all"; fi
[[ $bad == 0 ]] && echo "drawn: all checks passed"
exit $bad
