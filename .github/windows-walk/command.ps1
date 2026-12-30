# The `vault` command from start to finish, as someone uses it on Windows.
# Runs in PowerShell 7 and in Windows PowerShell 5.1. Invented data only.
#   command.ps1 VAULT.EXE
param([string]$v)
$ErrorActionPreference = "Continue"; $bad = 0
$d = Join-Path $env:TEMP ("vault-" + $PSVersionTable.PSVersion.Major); Remove-Item -Recurse -Force $d -ErrorAction SilentlyContinue; mkdir $d | Out-Null
$env:VAULT_FILE = "$d\v.db"; $p = "grün und blau"; $utf8 = New-Object System.Text.UTF8Encoding $false
function say($ok, $what) { if ($ok) { "ok   $what" } else { $script:bad++; "FAIL $what" } }
"--- PowerShell $($PSVersionTable.PSVersion), output encoding $($OutputEncoding.WebName), console $([Console]::OutputEncoding.WebName)"
# As the README says. PowerShell 5.1 would make "gr?n" of it.
$OutputEncoding = [Console]::OutputEncoding = $utf8
$said = $p, $p | & $v start; say ($LASTEXITCODE -eq 0) "start: $($said[0])"
$p, "Straße 4ß" | & $v add "Café Grün" --username "jörg" --password; say ($LASTEXITCODE -eq 0) "add, with umlauts in the name"
$got = $p | & $v get "Café Grün" --show; say ($got -ceq "Straße 4ß") "the same password comes back"
$got = $p | & $v get "café" username; say ($got -ceq "jörg") "found by part of its name"
$p, "erste Zeile", "zweite: grün" | & $v add Notizen --notes; say ($LASTEXITCODE -eq 0) "a note of two lines"
$got = $p | & $v get Notizen notes --show; say (($got -join "|") -ceq "erste Zeile|zweite: grün") "its two lines come back"
$got = $p | & $v list; say (($got -join "|") -match "Café Grün") "the list"
$null = "falsch" | & $v list 2>&1; say ($LASTEXITCODE -ne 0) "a wrong passphrase is refused"

# cmd: what's piped, read from a file and written to one.
function cmdRun($lines) { [IO.File]::WriteAllText("$d\t.cmd", (($lines -join "`r`n") + "`r`n"), $utf8); cmd /d /c "$d\t.cmd" 2>&1 }
[IO.File]::WriteAllText("$d\in.txt", "$p`r`n", $utf8)
$null = cmdRun "@chcp 65001 >nul", "@`"$v`" get `"Café Grün`" --show <`"$d\in.txt`" >`"$d\out.txt`""
$bytes = [IO.File]::ReadAllBytes("$d\out.txt"); say ($utf8.GetString($bytes).TrimEnd("`r", "`n") -ceq "Straße 4ß") "cmd: from a file, into a file"
$got = cmdRun "@chcp 65001 >nul", "@echo $p| `"$v`" check"; say ($LASTEXITCODE -eq 0) "cmd: what echo pipes: $(@($got)[-1])"
$null = cmdRun "@chcp 65001 >nul", "@`"$v`" export `"$d\Größe.csv`" <`"$d\in.txt`""; say (Test-Path "$d\Größe.csv") "cmd: a file name with umlauts"
# In the old alphabet nobody could type the passphrase again, so it's refused.
[IO.File]::WriteAllBytes("$d\old.txt", [byte[]](0x67, 0x72, 0x81, 0x6E, 13, 10))
$got = cmdRun "@set VAULT_FILE=$d\old.db", "@`"$v`" start <`"$d\old.txt`""; say ($LASTEXITCODE -ne 0 -and "$got" -match "chcp 65001" -and !(Test-Path "$d\old.db")) "cmd: a passphrase in the old alphabet: $got"
[IO.File]::WriteAllText("$d\wide.txt", "$p`r`n", [Text.Encoding]::Unicode)
$got = cmdRun "@set VAULT_FILE=$d\old.db", "@`"$v`" start <`"$d\wide.txt`""; say ($LASTEXITCODE -ne 0 -and !(Test-Path "$d\old.db")) "cmd: a passphrase in UTF-16: $got"

# Typed in a window of its own, where nothing that's typed shows.
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$env:VAULT_FILE = "$d\typed.db"
$w = Start-Process conhost.exe "cmd.exe /d /k `"$v`" start" -PassThru; Start-Sleep 4
$null = (New-Object -ComObject WScript.Shell).AppActivate($w.Id); Start-Sleep 1
foreach ($i in 1, 2) { [System.Windows.Forms.SendKeys]::SendWait("$p{ENTER}"); Start-Sleep 3 }
Start-Sleep 3
$s = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds; $b = New-Object System.Drawing.Bitmap $s.Width, $s.Height
[System.Drawing.Graphics]::FromImage($b).CopyFromScreen(0, 0, 0, 0, $b.Size); $b.Save("$PWD\console-$($PSVersionTable.PSVersion.Major).png")
$null = $p | & $v check; say ($LASTEXITCODE -eq 0) "a passphrase typed in a window is the one that's piped"
taskkill /f /t /pid $w.Id 2>&1 | Out-Null
if ($bad) { "$bad went wrong"; exit 1 }
exit 0
