# Rehearsal, part 2: a different, freshly installed Windows gets Margaret's files back.
# Usage: New-Windows.ps1 <backup folder>
param([string]$Backup)
$ErrorActionPreference = 'Stop'; $here = $PSScriptRoot; $fails = 0
function Check([string]$What, [bool]$Ok) { if ($Ok) { Write-Host "PASS  $What" -ForegroundColor Green } else { Write-Host "FAIL  $What" -ForegroundColor Red; $script:fails++ } }
function Py { $ErrorActionPreference = 'Continue'; python @args 2>&1 | ForEach-Object { "$_" } | Out-Host; $LASTEXITCODE }
pip install --quiet selenium 2>&1 | Out-Null
Check 'the USB itself arrived whole' ((Py "$here\files.py" check "$Backup\Files\C\Users\margaret" "$Backup\margaret.json") -eq 0)
# "Open Firefox once, then close it"
$ff = 'C:\Program Files\Mozilla Firefox\firefox.exe'; Start-Process $ff "--headless --screenshot $env:TEMP\x.png about:blank" -Wait; Start-Sleep 3
# Then the worst case: it was cut off, so its half-written databases are still lying in the profile.
Start-Process $ff '--headless about:blank'; Start-Sleep 20; Get-Process firefox -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep 3
Check 'the new Firefox left unfinished databases behind' (@(Get-ChildItem "$env:APPDATA\Mozilla\Firefox\Profiles\*\places.sqlite-wal" | Where-Object Length -gt 0).Count -gt 0)
$desk = [Environment]::GetFolderPath('Desktop'); $old = "$desk\OLD FILES"; Write-Host "Desktop: $desk"
@('2', 'y', 'y', 'y') + @('') * 10 | Set-Content "$env:TEMP\a.txt" -Encoding Ascii    # margaret, start, Firefox, delete Wi-Fi passwords
cmd /c "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$Backup\Restore tools\Restore-Windows.ps1`" < $env:TEMP\a.txt > $env:TEMP\out.txt 2>&1"
$out = Get-Content "$env:TEMP\out.txt"; $out | Where-Object { $_.Trim() -and $_ -notmatch 'New File' } | Select-Object -First 90 | Out-Host
Check 'the restore says every file matches' (($out -join "`n") -match 'All [\d,]+ restored files match the backup')
Check "every one of Margaret's files is on the new desktop, checked separately" ((Py "$here\files.py" check $old "$Backup\margaret.json") -eq 0)
Check 'OneDrive files are inside, app settings are not' ((Test-Path "$old\OneDrive\kept here.docx") -and -not (Test-Path "$old\AppData") -and -not (Test-Path "$old\NTUSER.DAT"))
$base = "$env:APPDATA\Mozilla\Firefox"; $rel = (Get-Content "$base\profiles.ini" | Where-Object { $_ -match '^Default=.*/' } | Select-Object -First 1) -replace '^Default='
Check 'Firefox on the new PC opens her bookmarks and passwords' ((Py "$here\browsers.py" check-firefox "$base\$($rel.Replace('/', '\'))") -eq 0)
Write-Host "`n$fails failed"; exit [int]($fails -gt 0)
