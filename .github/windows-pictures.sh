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
# What Windows sends when the screen locks.
if ($what -eq "lock") {
  Add-Type -Namespace W -Name U -MemberDefinition @"
[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern System.IntPtr FindWindowExW(System.IntPtr p, System.IntPtr a, string c, string t);
[DllImport("user32.dll")] public static extern System.IntPtr SendMessageW(System.IntPtr w, uint m, System.IntPtr a, System.IntPtr b);
"@
  $w = [W.U]::FindWindowExW([IntPtr](-3), [IntPtr]::Zero, "VaultWatch", $null)
  "its watcher: $w"
  [W.U]::SendMessageW($w, 0x2B1, [IntPtr]7, [IntPtr]::Zero) | Out-Null
}
# Until there's a window with this title, for at most a minute.
if ($what -eq "wait") {
  Add-Type -Namespace W -Name F -MemberDefinition '[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern System.IntPtr FindWindowW(string c, string t);'
  foreach ($i in 1..120) { if ([W.F]::FindWindowW("#32770", $value) -ne [IntPtr]::Zero) { break }; Start-Sleep -Milliseconds 500 }
  Start-Sleep -Seconds 1
}
# Closes the message of a runner that made its paging file.
if ($what -eq "dismiss") {
  Add-Type -Namespace W -Name D -MemberDefinition @"
[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern System.IntPtr FindWindowW(string c, string t);
[DllImport("user32.dll")] public static extern bool PostMessageW(System.IntPtr w, uint m, System.IntPtr a, System.IntPtr b);
"@
  $w = [W.D]::FindWindowW("#32770", "System Properties")
  if ($w -ne [IntPtr]::Zero) { "closed the runner's message"; [W.D]::PostMessageW($w, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null }
}
if ($what -eq "clear") { (New-Object -ComObject Shell.Application).MinimizeAll() }
if ($what -eq "click" -or $what -eq "drag") {
  Add-Type -Namespace W -Name M -MemberDefinition @"
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint f, uint x, uint y, uint d, System.UIntPtr e);
"@
  $x, $y, $rest = $value -split ","; [W.M]::SetCursorPos($x, $y) | Out-Null; Start-Sleep -Milliseconds 300
  [W.M]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
  if ($what -eq "drag") {
    $fx, $fy, $tx, $ty = $value -split "," | ForEach-Object { [int]$_ }
    foreach ($i in 1..10) { Start-Sleep -Milliseconds 60; [W.M]::SetCursorPos($fx + ($tx - $fx) * $i / 10, $fy + ($ty - $fy) * $i / 10) | Out-Null }
    Start-Sleep -Milliseconds 300
  }
  [W.M]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
}
if ($what -eq "clip") { "the clipboard has: " + [System.Windows.Forms.Clipboard]::GetText() }
X
ps() { timeout 100 powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -File keys.ps1 "$@"; }

# First GNUstep's plain theme.
start() { desktop/Vault.app/Vault.exe -GSTheme "$1" ${3:-} >pictures/log-$2.txt 2>&1 & app=$!; sleep 12; }
start GNUstep plain; ps shot "$P\\1-start.png"
ps type "{ENTER}"; sleep 3; ps shot "$P\\2-passphrase.png"
ps type "invented passphrase{TAB}invented passphrase{ENTER}"; sleep 8; ps shot "$P\\3-made.png"
# A saved copy, through Windows' own file window.
ps type "{TAB}{ENTER}"; ps wait "Save a copy"; ps shot "$P\\3-save.png"
ps type "a copy{ENTER}"; sleep 3; ps shot "$P\\3-saved.png"
ps type "{TAB}{ENTER}"; sleep 3; ps shot "$P\\4-empty.png"
ps type "^n"; sleep 2; ps type "Mail{TAB}anna"; sleep 1; ps shot "$P\\5-new.png"
ps type "{ENTER}"; sleep 3; ps shot "$P\\6-saved.png"
ps type "^b"; sleep 2; ps clip; ps shot "$P\\7-copied.png"
ps lock; sleep 3; ps shot "$P\\8-locked.png"
kill -0 $app && echo "still running"; tail -20 pictures/log-plain.txt; kill $app; sleep 2

# Then Cromatica, with the vault that's there now.
theme=../cromatica/theme/Cromatica.theme
if [ -d "$theme" ]; then
  ps clear; sleep 2
  start "$(cygpath -m "$PWD/$theme")" cromatica; ps shot "$P\\10-theme.png"
  ps click 500,690; sleep 1; ps shot "$P\\11-theme-locked.png"
  ps type "invented passphrase{ENTER}"; sleep 5; ps shot "$P\\12-theme-list.png"
  ps type "^n"; sleep 3; ps shot "$P\\13-theme-new.png"
  # Move it, fill the screen and come back.
  ps drag 307,30,277,50; sleep 1; ps shot "$P\\14-moved.png"
  ps click 847,50; sleep 2; ps shot "$P\\15-filled.png"
  ps click 947,38; sleep 2; ps shot "$P\\16-back.png"
  kill -0 $app && echo "still running"; tail -30 pictures/log-cromatica.txt; kill $app; sleep 2
  # The dialog of a runner that made its paging file may be in front.
  ps clear; sleep 2
  # On a screen that's set to 150%, and dark. Then at 200%.
  start "$(cygpath -m "$PWD/$theme")" large "-GSScaleFactor 1.5 -CromaticaAppearance dark"; sleep 2; ps dismiss; sleep 1; ps shot "$P\\17-large.png"
  ps click 500,403; ps type "invented passphrase{ENTER}"; sleep 7; ps shot "$P\\18-large-list.png"
  ps type "^n"; sleep 3; ps shot "$P\\19-large-new.png"
  kill $app; sleep 2
  start "$(cygpath -m "$PWD/$theme")" larger "-GSScaleFactor 2"; sleep 2; ps dismiss; sleep 1; ps shot "$P\\22-larger.png"
  ps click 500,425; ps type "invented passphrase{ENTER}"; sleep 7; ps shot "$P\\23-larger-list.png"
  kill $app
fi
