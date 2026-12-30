#!/bin/bash
# As leftovers.sh, on Windows, with only the keyboard. Invented data only.
#   leftovers-windows.sh VAULT-COMMAND PICTURES-FOLDER [THEME-FOLDER]
# Run it in the toolchain's shell, with the app built.
set -u
here=$(cd "$(dirname "$0")" && pwd); root=$here/../../..; vault=$1
T=$(mktemp -d); P=$(cygpath -w "$(cd "$2" && pwd)")
app=; finish() { [ -z "$app" ] || kill "$app" 2>/dev/null; rm -rf "$T"; }; trap finish EXIT
words=(Planted-Alpha-7731 "Planted Title Charlie" planted-user-delta planted-echo.test
  "Planted note foxtrot" Planted-Passphrase-golf Planted-Typed-hotel)
turn() {
turned=
for w in "$@"; do
  turned+=,$(printf %s "$w" | od -An -v -tu1 | tr -s ' \n' '\n\n' | while read -r b; do [ -z "$b" ] || printf %02x $((b ^ 85)); done)
done
turned=${turned#,}
}
turn "${words[@]%???}"
clang -O2 -Wall -o "$T/scan.exe" "$here/scan-windows.c" || exit 2
printf 'title,username,password,url,notes\n%s,%s,%s,https://%s,%s\n' \
  "${words[1]}" "${words[2]}" "${words[0]}" "${words[3]}" "${words[4]}" >"$T/in.csv"
mkdir "$T/v"; VAULT_FILE=$(cygpath -w "$T/v/v.db"); export VAULT_FILE
printf '%s\n%s\n' "${words[5]}" "${words[5]}" | "$vault" start >"$T/said" 2>&1 || { cat "$T/said"; exit 2; }
printf '%s\n' "${words[5]}" | "$vault" import "$(cygpath -w "$T/in.csv")" >"$T/said" 2>&1 || { cat "$T/said"; exit 2; }
rm "$T/in.csv"
code=$(printf '%s\n' "${words[5]}" | "$vault" recovery-code 2>/dev/null | grep -oE '([0-9A-Z]{4}-){7}[0-9A-Z]{4}')
cat >"$T/keys.ps1" <<'X'
param($what, $value)
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
if ($what -eq "clear") { (New-Object -ComObject Shell.Application).MinimizeAll() }
if ($what -eq "type") { [System.Windows.Forms.SendKeys]::SendWait($value) }
if ($what -eq "text") { [System.Windows.Forms.Clipboard]::SetText($value) }
if ($what -eq "picture") { [System.Windows.Forms.Clipboard]::SetImage([System.Drawing.Image]::FromFile($value)) }
if ($what -eq "shot") {
  $s = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $b = New-Object System.Drawing.Bitmap $s.Width, $s.Height
  [System.Drawing.Graphics]::FromImage($b).CopyFromScreen(0, 0, 0, 0, $b.Size)
  $b.Save($value)
}
if ($what -eq "front" -or $what -eq "click") {
  $x, $y = if ($value) { $value.Split(",") } else { 500, 660 }
  Add-Type -Namespace W -Name M -MemberDefinition @"
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint f, uint x, uint y, uint d, System.UIntPtr e);
"@
  [W.M]::SetCursorPos($x, $y) | Out-Null; Start-Sleep -Milliseconds 300
  [W.M]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); [W.M]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
}
X
ps() { powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w "$T/keys.ps1")" "$@"; }
type() { ps type "$1"; sleep "${2:-1}"; }
ps clear; sleep 1
"$root/desktop/Vault.app/Vault.exe" -GSTheme "${3:-GNUstep}" >"$T/v/log" 2>&1 & app=$!
sleep 12; ps front; sleep 1
pid=$(cat "/proc/$app/winpid")
look() { "$T/scan.exe" "$pid" "$turned" | tr -d '\r' >"$T/found"; }
bad=0
type "${words[5]}{ENTER}" 5; ps shot "$P\\30-memory-open.png"
type "^c" 2
type "^n" 2
type "${words[1]}{TAB}${words[2]}{TAB}^a${words[6]}" 1; ps shot "$P\\31-memory-typed.png"
look; grep -q '^word 6' "$T/found" || { echo "FAIL the password isn't found while it's shown: is this looking at all?"; tail -3 "$T/found"; bad=1; }
type "{ENTER}" 3
type "^f" 1; type "planted-user" 2; ps shot "$P\\32-memory-search.png"
for time in first second; do
  type "^l" 4; ps shot "$P\\33-memory-$time.png"
  look
  if grep -q '^word' "$T/found"; then
    echo "FAIL something is left after the $time locking"; head -90 "$T/found"; bad=1
  elif grep -q '^looked at [1-9]' "$T/found"; then echo "ok   nothing is left after the $time locking: $(head -1 "$T/found")"
  else echo "FAIL it couldn't look"; cat "$T/found"; bad=1; fi
  # With the eye, the passphrase is in a plain field.
  type "${words[5]}{TAB} " 1; type "{ENTER}" 5
done
# A one-time code from a copied picture, and one from copied text. How to make
# them has to go with the lock.
key=$(printf Planted-Code-juliet7 | base32 | tr -d '=\r\n'); text=$(printf Planted-Code-kilo-99 | base32 | tr -d '=\r\n')
type "^+t" 2; ps picture "$(cygpath -w "$here/../code.png")"; ps click 857,371; sleep 3; ps shot "$P\\37-memory-codes-picture.png"
ps text "otpauth://totp/Planted%20Text:someone?secret=$text"; ps click 857,213; sleep 3; ps shot "$P\\38-memory-codes.png"
turn "${key%???}" "${text%???}" Planted-Code-juli Planted-Code-kilo; type "^l" 4; look
if grep -q '^word' "$T/found"; then echo "FAIL how to make a code is left after locking"; head -40 "$T/found"; bad=1
elif grep -q '^looked at [1-9]' "$T/found"; then echo "ok   how to make a code is gone"
else echo "FAIL it couldn't look"; cat "$T/found"; bad=1; fi
words+=("$key" "$text")
# A wrong passphrase is often the right one with a slip in it.
type "^l" 4; slip=Planted-Mistyped-india; turn "${slip%???}"
for eye in shown hidden; do
  type "$slip" 1; [ $eye = shown ] && type "{TAB} " 1
  look; grep -q '^word 0' "$T/found" || { echo "FAIL a wrong passphrase isn't found while it's there ($eye)"; bad=1; }
  type "{ENTER}" 6; ps shot "$P\\36-memory-refused-$eye.png"; look
  if grep -q '^word' "$T/found"; then echo "FAIL a wrong passphrase is left ($eye)"; head -40 "$T/found"; bad=1
  elif grep -q '^looked at [1-9]' "$T/found"; then echo "ok   a wrong passphrase is gone ($eye)"
  else echo "FAIL it couldn't look"; cat "$T/found"; bad=1; fi
  [ $eye = shown ] && type "{TAB} " 1
done
# A recovery code opens everything, so a typed one matters more than a password.
type "{TAB}{TAB}{TAB} " 2; type "$code{TAB}${words[5]}{TAB}${words[5]}" 1; ps shot "$P\\34-memory-code.png"
turn "${code%???}"; look
grep -q '^word 0' "$T/found" || { echo "FAIL the recovery code isn't found while it's shown"; bad=1; }
type "{ENTER}" 7; ps shot "$P\\35-memory-recovered.png"; type "^l" 4; look
if grep -q '^word' "$T/found"; then echo "FAIL the recovery code is left after locking"; head -40 "$T/found"; bad=1
elif grep -q '^looked at [1-9]' "$T/found"; then echo "ok   the recovery code is gone"
else echo "FAIL it couldn't look"; cat "$T/found"; bad=1; fi
kill "$app"; app=; sleep 2
n=$(printf '%s\n' "${words[5]}" | "$vault" list Planted 2>/dev/null | grep -cE 'Pictured|Planted Text')
[ "$n" = 2 ] || { echo "FAIL $n of 2 codes were brought in"; bad=1; }
for w in "${words[@]}"; do
  if grep -rlaF -- "$w" "$T/v" "$LOCALAPPDATA/CrashDumps" 2>/dev/null; then echo "FAIL “$w” is in a file"; bad=1; fi
done
[ $bad = 0 ] && echo "ok   nothing is in the files"
exit $bad
