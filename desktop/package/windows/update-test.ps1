# Install 0.0.1, let it find, fetch and put in place 0.0.2. The key is made up
# here and thrown away. Only for a machine that is thrown away too, after the
# walk, which leaves a vault. Usage: update-test.ps1 PACKAGER PICTURES-FOLDER
param([string]$Packager, [string]$Out)
$ErrorActionPreference = "Stop"
# GNUstep's compiler has to be found before the one this machine came with, but
# Python has to stay the machine's own.
$python = (Get-Command python).Source; $env:PATH = "C:\gs\clang64\bin;$env:PATH"
$here = $PSScriptRoot; $up = Split-Path $here; $dir = "C:\updates"; mkdir -Force $dir, C:\walkup | Out-Null
$bytes = New-Object byte[] 32; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
$seed = -join ($bytes | ForEach-Object { $_.ToString("x2") }); $env:VAULT_THROWAWAY_KEY = "yes"
$key = ($seed | & $python "$up\sign-feed.py" --public).Trim(); if ($LASTEXITCODE) { throw "no key" }
foreach ($v in "0.0.1", "0.0.2") {
  & $python "$up\update-test.py" manifest "$here\package.manifest.json" "$here\update-test.json" $key dist/stage $v
  if ($LASTEXITCODE) { throw "no manifest" }
  & "$Packager\scripts\run-packaging-pipeline.ps1" -Manifest "$here\update-test.json" -Backend msi -SkipBuild -SkipStage -SkipHostPreflight -PackageVersion $v | Select-Object -Last 3
}
Copy-Item "$here\dist\update-test\packages\*.msi" $dir; Get-ChildItem $dir | Select-Object Name, Length | Out-String
$made = (Get-ChildItem "$here\dist\update-test\packages\*0.0.2*.update-feed.json").FullName
& $python "$up\update-test.py" feed $made "$dir\feed.json" "http://127.0.0.1:8123"; if ($LASTEXITCODE) { throw "no feed" }
$seed | & $python "$up\sign-feed.py" "$dir\feed.json" $dir; if ($LASTEXITCODE) { throw "not signed" }
$web = Start-Process $python -ArgumentList "-m http.server 8123 --bind 127.0.0.1 --directory $dir" -PassThru -WindowStyle Hidden -RedirectStandardError "$dir\web.txt"
try {
  $first = (Get-ChildItem "$dir\*0.0.1*.msi").FullName
  $p = Start-Process msiexec -ArgumentList "/i `"$first`" /qn /l*v `"$Out\update-first.txt`"" -Wait -PassThru
  if ($p.ExitCode) { throw "msiexec ended with $($p.ExitCode)" }
  Copy-Item "$here\..\..\..\.github\windows-walk\walk.ps1", "$here\..\..\..\.github\windows-walk\update.txt" C:\walkup
  $env:PATH = "$env:SystemRoot\system32;$env:SystemRoot;$env:SystemRoot\System32\WindowsPowerShell\v1.0"
  Get-ChildItem env: | Where-Object Name -Match '^(GNUSTEP|GP_|MSYS|VAULT)' | ForEach-Object { Remove-Item "env:$($_.Name)" }
  $env:GP_UPDATER_FEED_URL = "http://127.0.0.1:8123/feed.json"
  powershell -STA -NoProfile -ExecutionPolicy Bypass -File C:\walkup\walk.ps1 C:\walkup\update.txt
  $walked = $LASTEXITCODE
  mkdir -Force "$Out\update" | Out-Null; Copy-Item C:\walkup\out\*.jpg, C:\walkup\out\log.txt "$Out\update"
  Get-ChildItem "$env:LOCALAPPDATA\VaultUpdate" -ErrorAction SilentlyContinue | Copy-Item -Destination "$Out\update" -Exclude downloads
  Get-Content C:\walkup\out\log.txt
  if ($walked) { throw "the walk failed" }
  # From Windows Installer itself: where it lists programs differs by machine.
  $wi = New-Object -ComObject WindowsInstaller.Installer
  $is = @($wi.RelatedProducts("{E5050508-629B-43CE-908F-EEC85B1EAD8E}") | ForEach-Object { $wi.ProductInfo($_, "VersionString") })
  "installed: $is"
  if ($is.Count -ne 1 -or $is[0] -notlike "0.0.2*") { throw "0.0.2 isn't what's installed" }
  if (!(Get-Process Vault -ErrorAction SilentlyContinue)) { throw "it didn't open again" }
} finally { Stop-Process -Id $web.Id; Get-Process Vault -ErrorAction SilentlyContinue | Stop-Process }
