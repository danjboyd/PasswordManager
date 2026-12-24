#!/bin/bash
# Start the app on Windows, use it a little with invented data, and keep
# pictures of the screen.
set -u
mkdir -p pictures; P=$(cygpath -w "$PWD/pictures")
export PATH="$PWD/../trellis/obj:$PATH" VAULT_FILE=$(cygpath -w "$PWD/pictures/v.db")
cat >keys.ps1 <<'X'
param($what, $value)
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
if ($what -eq "type") { [System.Windows.Forms.SendKeys]::SendWait($value) }
if ($what -eq "shot") {
  $s = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $b = New-Object System.Drawing.Bitmap $s.Width, $s.Height
  [System.Drawing.Graphics]::FromImage($b).CopyFromScreen(0, 0, 0, 0, $b.Size)
  $b.Save($value)
}
X
ps() { powershell.exe -NoProfile -ExecutionPolicy Bypass -File keys.ps1 "$@"; }
desktop/Vault.app/Vault.exe -GSTheme GNUstep >pictures/log.txt 2>&1 &
app=$!
sleep 15; ps shot "$P\\1-start.png"
ps type "{ENTER}"; sleep 3; ps shot "$P\\2-passphrase.png"
ps type "invented passphrase{TAB}invented passphrase{ENTER}"; sleep 8; ps shot "$P\\3-made.png"
kill -0 $app && echo "still running"; tail -20 pictures/log.txt
kill $app
