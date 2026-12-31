#!/bin/sh
# alone.sh SIMULATOR PORT VAULT-COMMAND: what's left in Vault's memory after
# locking when Apple's test library isn't in it. That library leaves words there
# itself, so testNothingLeftInMemory has to tell them apart from Vault's. Here
# there's nothing to tell apart: every word that's found counts.
# The vault opens, every tab is shown, a new entry's names are typed and searched
# for, then an entry shows with its password, and it locks there. The test does
# more: it copies and tries a wrong passphrase.
# look.py answers on PORT.
set -eu
id=$1; port=$2; vault=$3
app=io.github.danjboyd.Vault
d=$(mktemp -d); trap 'rm -r "$d"; xcrun simctl uninstall "$id" $app || true' EXIT
export VAULT_FILE="$d/Vault.db"
printf 'an invented one\nan invented one\n' | "$vault" start >/dev/null
cat >"$d/planted.csv" <<END
title,username,password,url,notes
Planted Title Charlie,planted-user-delta,Planted-Alpha-7731,https://planted-echo.test,Planted note foxtrot
END
printf 'an invented one\n' | "$vault" import "$d/planted.csv" | tail -1
printf 'an invented one' >"$d/pass"
cp "$VAULT_FILE" "$d/fresh"
xcodebuild build -quiet -project apple/Phone.xcodeproj -scheme Phone -destination "id=$id" \
  -derivedDataPath build CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
xcrun simctl install "$id" build/Build/Products/Debug-iphonesimulator/Vault.app
bad=0; busy=
trap 'kill $busy 2>/dev/null || true; rm -r "$d"; xcrun simctl uninstall "$id" $app || true' EXIT
if [ "${LOADED:-}" = yes ]; then for k in 1 2 3 4; do yes >/dev/null & busy="$busy $!"; done; fi
for i in 1 2 3 4 5 6 7 8; do
  # Freshly installed every other time.
  if [ $((i % 2)) = 1 ]; then xcrun simctl uninstall "$id" $app || true; xcrun simctl install "$id" build/Build/Products/Debug-iphonesimulator/Vault.app; rm -f "$d/pass.clear"; fi
  # Each time without the entry that was typed last time.
  rm -f "$d/pass.lock" "$d/pass.done" "$d/pass.clear" "$VAULT_FILE"*; cp "$d/fresh" "$VAULT_FILE"
  SIMCTL_CHILD_VAULT_KEEPS=$(((i + 1) / 2 % 2)) SIMCTL_CHILD_VAULT_FILE=$VAULT_FILE SIMCTL_CHILD_VAULT_ALONE=$d/pass SIMCTL_CHILD_MallocStackLogging=lite \
    xcrun simctl launch "$id" $app >/dev/null
  n=0; while [ ! -s "$d/pass.done" ] && [ $n -lt 90 ]; do sleep 1; n=$((n + 1)); done
  echo " alone $i, keeps $(((i + 1) / 2 % 2)), $(cat "$d/pass.done" 2>/dev/null || echo "it never got to the end")"
  curl -sS --max-time 300 "http://127.0.0.1:$port/lab/count" >"$d/open"
  [ "$i" -gt 1 ] || xcrun simctl io "$id" screenshot "${RUNNER_TEMP:-$d}/alone-open.png" 2>/dev/null
  touch "$d/pass.lock"
  sleep 12
  curl -sS --max-time 900 "http://127.0.0.1:$port/lab/look" >"$d/locked"
  echo " cleared $i: $(tr '\n' ' ' <"$d/pass.clear" 2>/dev/null)"
  if grep -qE '^[1-9][0-9]* [Pp]lanted' "$d/locked"; then
    sleep 40; curl -sS --max-time 900 "http://127.0.0.1:$port/lab/count" | grep -E '^[1-9]' | sed "s/^/ later $i: /" || true
  fi
  [ "$i" -gt 1 ] || xcrun simctl io "$id" screenshot "${RUNNER_TEMP:-$d}/alone-locked.png" 2>/dev/null
  grep -E 'Planted|planted|READ|FAIL' "$d/open" | head -11 | sed "s/^/ alone $i, open: /"
  if ! grep -qE '^[1-9][0-9]* Planted Title Charlie' "$d/open" || ! grep -qE '^[1-9][0-9]* Planted-Alpha' "$d/open"; then
    echo " FAIL alone $i: the name and password aren't found while they're shown, so this shows nothing"; bad=1
  elif ! grep -qE '^typed: (keyboard|field); searched: (keyboard|field), 1 found$' "$d/pass.done" \
    || ! grep -qE '^[1-9][0-9]* Planted Typed India' "$d/open" || ! grep -qE '^[1-9][0-9]* planted-typed' "$d/open"; then
    echo " FAIL alone $i: the typed names didn't arrive, so this shows nothing about them"; bad=1
  elif ! grep -q '^READ ' "$d/locked"; then
    echo " FAIL alone $i: it couldn't look"; cat "$d/locked"; bad=1
  elif ! grep -q ' 0 more in what the test wrote' "$d/locked"; then
    echo " FAIL alone $i: the test library was here"; grep '^READ ' "$d/locked"; bad=1
  elif grep -qE '^[1-9][0-9]* [Pp]lanted' "$d/locked"; then
    echo " FAIL alone $i: left after locking"; cut -c1-6000 "$d/locked"; bad=1
  else
    echo " ok   alone $i: nothing is left after locking"
  fi
  xcrun simctl terminate "$id" $app || true
done
exit $bad
