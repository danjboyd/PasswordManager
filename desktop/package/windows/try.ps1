# Install the MSI as an ordinary person would, use the app, and remove it.
# Invented data only. Usage: try.ps1 MSI PICTURES-FOLDER
param([string]$Msi, [string]$Out)
$ErrorActionPreference = "Stop"
$Msi = (Resolve-Path $Msi).Path; $Out = (Resolve-Path $Out).Path
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
function shot($n) {
  $s = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $b = New-Object System.Drawing.Bitmap $s.Width, $s.Height
  [System.Drawing.Graphics]::FromImage($b).CopyFromScreen(0, 0, 0, 0, $b.Size)
  $b.Save("$Out\$n.png")
}
function keys($k, $wait = 2) { [System.Windows.Forms.SendKeys]::SendWait($k); Start-Sleep $wait }
function msi($what, $log) {
  $p = Start-Process msiexec -ArgumentList "$what `"$Msi`" /qn /l*v `"$Out\$log.txt`"" -Wait -PassThru
  if ($p.ExitCode -ne 0) { throw "msiexec $what ended with $($p.ExitCode)" }
}
# Nothing of the toolchain may help it.
$env:PATH = "$env:SystemRoot\system32;$env:SystemRoot;$env:SystemRoot\System32\WindowsPowerShell\v1.0"
Get-ChildItem env: | Where-Object Name -Match '^(GNUSTEP|GP_|MSYS|VAULT)' | ForEach-Object { Remove-Item "env:$($_.Name)" }
$data = "$env:LOCALAPPDATA\Vault"
if (Test-Path "$data\Vault.db") { throw "someone has a vault here, so this isn't the place to try it" }


msi "/i" "install"
$removed = $false
try {
$link = Get-ChildItem "$env:APPDATA\Microsoft\Windows\Start Menu\Programs", "$env:ProgramData\Microsoft\Windows\Start Menu\Programs" -Recurse -Filter "Vault.lnk"
if (!$link) { throw "nothing in the Start menu" }
"Start menu: $($link.FullName)"
$exe = (New-Object -ComObject WScript.Shell).CreateShortcut($link[0].FullName).TargetPath
"it starts $exe"
$home1 = Split-Path $exe
if ($home1 -eq $data) { throw "it was installed over the vault's own folder" }
"installed: {0:N0} MB" -f ((Get-ChildItem $home1 -Recurse | Measure-Object Length -Sum).Sum / 1MB)

Start-Process $link[0].FullName; Start-Sleep 15; shot "20-installed"
$app = Get-Process Vault -ErrorAction SilentlyContinue | Where-Object Path -Like "*Vault.app*"
if (!$app) { throw "the app isn't running" }
keys "{ENTER}"; keys "invented passphrase{TAB}invented passphrase{ENTER}" 8; keys "{TAB}{TAB}{ENTER}" 3
keys "^n"; keys "Mail{TAB}anna"; keys "{ENTER}" 3; keys "^b"; shot "21-used"
$clip = [System.Windows.Forms.Clipboard]::GetText()
if ($clip.Length -lt 12) { throw "no password was copied" }
$db = Get-ChildItem $data -Recurse -Filter "Vault.db" | Select-Object -First 1
if (!$db) { throw "no vault where it belongs" }
"the vault: $($db.FullName)"
# It asks its own libraries only.
$app.Refresh()
$other = $app.Modules | Where-Object { $_.FileName -notlike "$home1\*" -and $_.FileName -notlike "$env:SystemRoot\*" }
if ($other) { throw "it uses $($other.FileName)" }
$app.CloseMainWindow() | Out-Null; Start-Sleep 4
"after closing its window: $(if ($app.HasExited) { 'it ended' } else { 'still running' })"
if (!$app.HasExited) { $app.Kill() }

msi "/x" "remove"; $removed = $true
Start-Sleep 2
if (Test-Path $exe) { throw "it's still there" }
$left = Get-ChildItem $home1 -Recurse -File -ErrorAction SilentlyContinue
if ($left) { throw "left behind: $($left.FullName -join ', ')" }
if (Get-Process gdnc, gpbs -ErrorAction SilentlyContinue | Where-Object Path -Like "$home1\*") { throw "its helpers still run" }
if (Test-Path $link[0].FullName) { throw "still in the Start menu" }
if (!(Test-Path $db.FullName)) { throw "removing the app removed the vault" }
"removed, and the vault is still there"
} finally {
  if (!$removed) { shot "29-failed"; Get-Process Vault -ErrorAction SilentlyContinue | Where-Object Path -Like "*VaultApp*" | Stop-Process; msi "/x" "remove-after-failure" }
}
