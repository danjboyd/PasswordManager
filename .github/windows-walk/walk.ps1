# Try Vault on pwm's desktop, with invented data only. Everything stays in
# C:\Users\pwm\vt and pwm's own Vault folder. Leaves out\result.zip.
#   walk.ps1 STEPS.txt      (Vault-0.0.1-win64-portable.zip lies beside it)
param([string]$Steps)
$d = $PSScriptRoot; Set-Location $d; $ErrorActionPreference = "Continue"
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace W -Name M -MemberDefinition @"
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint f, uint x, uint y, int d, System.UIntPtr e);
[DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow();
public struct RECT { public int L, T, R, B; }
[DllImport("user32.dll")] public static extern bool GetWindowRect(System.IntPtr w, out RECT r);
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr w, out uint p);
[DllImport("user32.dll")] public static extern bool MoveWindow(System.IntPtr w, int x, int y, int cx, int cy, bool draw);
[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowTextW(System.IntPtr w, System.Text.StringBuilder s, int n);
"@
$z = [UIntPtr]::Zero
function grab {
  $s = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $b = New-Object System.Drawing.Bitmap $s.Width, $s.Height
  $g = [System.Drawing.Graphics]::FromImage($b); $g.CopyFromScreen(0, 0, 0, 0, $b.Size); $g.Dispose(); $b
}
function sum($b) {
  $m = New-Object IO.MemoryStream; $t = New-Object System.Drawing.Bitmap $b, 400, 300
  $t.Save($m, [System.Drawing.Imaging.ImageFormat]::Bmp); $t.Dispose()
  [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($m.ToArray()))
}
# Two equal pictures 250 ms apart, or 6 seconds.
function settle { $last = ""; foreach ($i in 1..24) { Start-Sleep -Milliseconds 250; $b = grab; $h = sum $b; $b.Dispose(); if ($h -eq $last) { return }; $last = $h }; "never settled" }
function at($x, $y) { [W.M]::SetCursorPos([int]$x, [int]$y) | Out-Null; Start-Sleep -Milliseconds 80 }
function rect { $r = New-Object W.M+RECT; [W.M]::GetWindowRect([W.M]::GetForegroundWindow(), [ref]$r) | Out-Null; $r }
function inFront { $n = [uint32]0; [W.M]::GetWindowThreadProcessId([W.M]::GetForegroundWindow(), [ref]$n) | Out-Null; (Get-Process -Id $n -ErrorAction SilentlyContinue).ProcessName }
function step($l) {
  $c, $a = $l -split " ", 2; $p = "$a" -split ","
  # GitHub's Windows opens this by itself when it made its paging file.
  if ((inFront) -eq "SystemPropertiesPerformance") { "closed Windows' Performance Options"; Stop-Process -Name SystemPropertiesPerformance -Force; Start-Sleep 1; step "vault" }
  # What's meant for Vault goes to nothing else.
  if ($c -in "keys", "win", "winr", "windbl", "windrag", "corner" -and (inFront) -ne "Vault") {
    $script:lost++; "LOST: $(inFront) is in front, not Vault"; return
  }
  switch ($c) {
    "keys"   { [System.Windows.Forms.SendKeys]::SendWait($a); settle }
    "click"  { at $p[0] $p[1]; [W.M]::mouse_event(2,0,0,0,$z); Start-Sleep -Milliseconds 50; [W.M]::mouse_event(4,0,0,0,$z); settle }
    "double" { at $p[0] $p[1]; foreach ($i in 1,2) { [W.M]::mouse_event(2,0,0,0,$z); [W.M]::mouse_event(4,0,0,0,$z); Start-Sleep -Milliseconds 60 }; settle }
    "right"  { at $p[0] $p[1]; [W.M]::mouse_event(8,0,0,0,$z); [W.M]::mouse_event(16,0,0,0,$z); settle }
    "move"   { at $p[0] $p[1]; settle }
    "wheel"  { at $p[0] $p[1]; [W.M]::mouse_event(0x800,0,0,[int]$p[2],$z); settle }
    "drag"   { at $p[0] $p[1]; [W.M]::mouse_event(2,0,0,0,$z); foreach ($i in 1..12) { Start-Sleep -Milliseconds 40; [W.M]::SetCursorPos([int]$p[0]+([int]$p[2]-[int]$p[0])*$i/12, [int]$p[1]+([int]$p[3]-[int]$p[1])*$i/12) | Out-Null }; Start-Sleep -Milliseconds 200; [W.M]::mouse_event(4,0,0,0,$z); settle }
    "shot"   { $b = grab; $b.Save("$d\out\$a.jpg", $jpeg, $q); $b.Dispose() }
    # From the front window's corners: win x,y  winr x-from-the-right,y  windrag / winrdrag fx,fy,dx,dy
    "win"    { $r = rect; step "click $($r.L + [int]$p[0]),$($r.T + [int]$p[1])" }
    "winr"   { $r = rect; step "click $($r.R - [int]$p[0]),$($r.T + [int]$p[1])" }
    "windbl" { $r = rect; step "double $($r.L + [int]$p[0]),$($r.T + [int]$p[1])" }
    "windrag" { $r = rect; $x = $r.L + [int]$p[0]; $y = $r.T + [int]$p[1]; step "drag $x,$y,$($x + [int]$p[2]),$($y + [int]$p[3])" }
    "corner" { $r = rect; $x = $r.R - 3; $y = $r.B - 3; step "drag $x,$y,$($x + [int]$p[0]),$($y + [int]$p[1])" }
    "rect"   { $r = rect; "window $($r.L),$($r.T) $($r.R - $r.L)x$($r.B - $r.T)" }
    "clip"   { "clipboard: " + [System.Windows.Forms.Clipboard]::GetText().Length + " characters"; ([System.Windows.Forms.Clipboard]::GetDataObject().GetFormats()) -join ", " }
    "front"  { $s = New-Object Text.StringBuilder 300; [W.M]::GetWindowTextW([W.M]::GetForegroundWindow(), $s, 300) | Out-Null; "front: $s" }
    "vault"  { $v = Get-Process Vault -ErrorAction SilentlyContinue | Where-Object MainWindowHandle -NE 0 | Select-Object -First 1; (New-Object -ComObject WScript.Shell).AppActivate($v.Id) | Out-Null; settle }
    "place"  { [W.M]::MoveWindow([W.M]::GetForegroundWindow(), $p[0], $p[1], $p[2], $p[3], $true) | Out-Null; settle }
    # What Vault worked since the last time, in ms, and its memory. "cpu NAME,LETTERS,LIMIT" also checks the time per letter.
    "cpu"    {
      $v = Get-Process Vault | Sort-Object WorkingSet64 | Select-Object -Last 1; $now = $v.TotalProcessorTime.TotalMilliseconds; $ms = $now - $script:cpu; $script:cpu = $now
      "$($p[0]): {0:N0} ms, {1:N0} MB" -f $ms, ($v.PrivateMemorySize64 / 1MB)
      if ($p[1]) { $each = $ms / [int]$p[1]; "  {0:N0} ms per letter" -f $each; if ($each -gt [int]$p[2]) { $script:slow++; "SLOW: $a" } }
    }
    "must"   { if (Invoke-Expression $a) { "yes" } else { $script:wrong++; "NOT SO: $a" } }
    "wait"   { Start-Sleep -Milliseconds ([int]$a) }
    "run"    { Invoke-Expression $a 2>&1 | Out-String }
    default  { "unknown step: $l" }
  }
}
[W.M]::SetProcessDPIAware() | Out-Null
$jpeg = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object MimeType -EQ "image/jpeg"
$q = New-Object System.Drawing.Imaging.EncoderParameters 1; $q.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality), 55L
Remove-Item -Recurse -Force out -ErrorAction SilentlyContinue; mkdir out | Out-Null
$lost = 0; $slow = 0; $wrong = 0; $cpu = 0
$log = foreach ($l in Get-Content $Steps -Encoding UTF8) {
  if (!$l -or $l[0] -eq "#") { continue }
  $t = Get-Date; "> $l"; try { step $l } catch { $wrong++; "ERROR: $_" }; "  {0:N1} s" -f ((Get-Date) - $t).TotalSeconds
}
$log | Set-Content out\log.txt -Encoding UTF8
Compress-Archive out\* out\result.part.zip; Move-Item out\result.part.zip out\result.zip
if ($lost) { Get-Content out\log.txt; Write-Error "$lost steps didn't reach Vault"; exit 1 }
if ($slow) { Get-Content out\log.txt; Write-Error "$slow steps were too slow"; exit 1 }
if ($wrong) { Get-Content out\log.txt; Write-Error "$wrong steps went wrong"; exit 1 }
