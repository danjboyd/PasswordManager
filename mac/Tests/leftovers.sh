#!/bin/bash
# leftovers.sh TEST-PROGRAM VAULT-COMMAND FONTS-FOLDER: see leftovers.m.
# Then it looks in the files that were made, and for crash reports.
set -u
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
words=(Planted-Alpha-7731 "Planted Title Charlie" planted-user-delta planted-echo.test
  "Planted note foxtrot" Planted-Passphrase-golf Planted-Typed-hotel "Planted Vault India" "Planted Person Juliet"
  Planted-Mistyped-kilo KBWGC3TUMVSC2Q3PMRSS22TVNRUWK5BX)
turned=$(python3 -c "import sys; print(','.join(''.join('%02x' % (b ^ 0x55) for b in s.encode()) for s in sys.argv[1:]))" "${words[@]}")
printf 'title,username,password,url,notes,totp\n%s,%s,%s,https://%s,%s,%s\n' \
  "${words[1]}" "${words[2]}" "${words[0]}" "${words[3]}" "${words[4]}" "${words[10]}" >"$T/in.csv"
mkdir "$T/home"; export VAULT_FILE=$T/home/v.db VAULT_TOOL=$2
printf '%s\n%s\n' "${words[5]}" "${words[5]}" | "$2" start >/dev/null 2>&1 || { echo "FAIL no vault"; exit 1; }
printf '%s\n' "${words[5]}" | "$2" import "$T/in.csv" >/dev/null 2>&1 || { echo "FAIL no import"; exit 1; }
rm "$T/in.csv"
# A shared vault on a small server (core/sync/examples/small-server.rs).
lab=http://127.0.0.1:17771/lab
say() { printf '%s\n' "${words[5]}" "$@"; }
say "$(curl -sf $lab/invitation)" | "$2" join >/dev/null || { echo "FAIL not connected"; exit 1; }
say | "$2" new-vault "${words[7]}" >/dev/null || { echo "FAIL no shared vault"; exit 1; }
say "$(curl -sf $lab/person)" | "$2" share --yes "${words[7]}" "${words[8]}" >/dev/null || { echo "FAIL not shared"; exit 1; }
cp "$VAULT_FILE" "$T/fresh.db"
bad=0
# Once as it is, and once with the system wiping what a program gives back.
LEFTOVERS_CLASSES=1 MallocScribble=1 "$1" "$3" "$turned" 2>&1 | sed "s/^/wiped: /"
rm -f "$VAULT_FILE"*; cp "$T/fresh.db" "$VAULT_FILE"
"$1" "$3" "$turned" 2>&1 | tee "$T/home/log"; [ "${PIPESTATUS[0]}" = 0 ] || bad=1
# Crashes with a password on the screen and in the clipboard. The report and the
# system's log mustn't have it.
reports=$HOME/Library/Logs/DiagnosticReports
for how in memory exception; do
  rm -f "$VAULT_FILE"*; cp "$T/fresh.db" "$VAULT_FILE"; touch "$T/mark"
  LEFTOVERS_CRASH=$how "$1" "$3" "$turned" 2>&1 | tee "$T/home/log-$how" | grep '^FAIL' && bad=1
  for _ in $(seq 60); do
    new=$(find "$reports" -name "$(basename "$1")*" -newer "$T/mark" 2>/dev/null | head -1); [ -n "$new" ] && break; sleep 1
  done
  if [ -z "$new" ]; then echo "FAIL the crash ($how) left no report, so nothing was looked at"; bad=1; continue; fi
  sleep 2; mkdir -p "$(dirname "$1")/pictures"; cp "$new" "$(dirname "$1")/pictures/crash-$how.ips"
  /usr/bin/log show --last 3m --info --debug --predicate "process == \"$(basename "$1")\" OR process == \"ReportCrash\"" >"$T/syslog" 2>/dev/null
  echo "      crash ($how): a report of $(wc -c <"$new") bytes, $(wc -l <"$T/syslog") lines in the log"
  for w in "${words[@]%???}"; do
    for f in "$new" "$T/syslog"; do
      if tr -d '\000' <"$f" | grep -qaF -- "$w"; then echo "FAIL “$w” is in $(basename "$f") after a crash"; bad=1; fi
    done
  done
done
for w in "${words[@]%???}"; do
  if grep -rlaF -- "$w" "$T/home" "$HOME/Library/Logs/DiagnosticReports" "$HOME/Library/Preferences" \
    "$HOME/Library/Saved Application State" "$HOME/Library/Caches" 2>/dev/null; then
    echo "FAIL “$w” is in a file"; bad=1
  fi
done
exit $bad
