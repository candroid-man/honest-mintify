#Requires -Version 5.1
<#
.SYNOPSIS
  Puts a backup made by Backup.ps1 into an OLD FILES folder on the signed-in user's desktop, and checks it.
.DESCRIPTION
  The old folders (Desktop, Downloads, Music...) are kept as they were inside it. AppData, other drives and folders outside the user's own
  are not restored automatically; they are listed so you can copy what is needed.
#>
[CmdletBinding()]
param([string]$Backup, [string]$User, [string]$TargetProfile = $env:USERPROFILE, [string]$Desktop, [switch]$Unattended)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib\Common.ps1"
. "$PSScriptRoot\lib\Wifi.ps1"
if (-not $Backup) { $Backup = Split-Path $PSScriptRoot }   # not a param default: PowerShell 5.1 leaves $PSScriptRoot empty there

function Restore-Firefox([string]$From) {
    $base = Join-Path $TargetProfile 'AppData\Roaming\Mozilla\Firefox'; $ini = Join-Path $base 'profiles.ini'
    while (-not (Test-Path -LiteralPath $ini) -or (Get-Process firefox -ErrorAction SilentlyContinue)) {
        if ($Unattended) { Warn 'Firefox is not set up or is still open.'; return }
        if (-not (Ask 'Install Firefox, open it once, then close it. Ready? (n = skip Firefox)' $true)) { return }
    }
    $text = Get-Content -LiteralPath $ini
    $rel = $null; $in = $false
    foreach ($l in $text) { if ($l -match '^\[') { $in = $l -like '`[Install*' } elseif ($in -and $l -match '^Default=(.+)$') { $rel = $Matches[1]; break } }
    if (-not $rel) { Warn 'Could not tell which Firefox profile is in use. Copy it by hand.'; return }
    $to = Join-Path $base ($rel -replace '/', '\')
    $keep = "$to.before-restore-$(Get-Date -Format yyyyMMddHHmmss)"
    Copy-Item -LiteralPath $to -Destination $keep -Recurse -Force
    # /MIR, not /E: a places.sqlite-wal left by the new Firefox would be replayed over the old bookmarks and wipe them.
    robocopy $From $to /MIR /R:1 /W:1 /XF compatibility.ini parent.lock /NJH /NJS /NDL /NP /NFL | Out-Null
    if ($LASTEXITCODE -ge 8) { Warn "Firefox profile did not copy completely. The original is in $keep" } else { Good 'Firefox bookmarks, passwords and settings are back.' }
}

try {
    Say "`n  Honest Repair - restore to Windows`n" Cyan
    if (-not (Test-Path -LiteralPath (Join-Path $Backup 'SHA256SUMS.txt'))) { Die "$Backup is not a finished backup." }
    $Backup = (Get-Item -LiteralPath $Backup).FullName.TrimEnd('\')
    Import-Core
    [HonestBackup.KeepAwake]::Start()

    # Reports\People.txt says whose folders are in Files. Backups made before it existed have Files\C\Users\name instead.
    $list = Join-Path $Backup 'Reports\People.txt'; $homes = @(); $top = 'Files'
    if (Test-Path -LiteralPath $list) {
        $top = 'Other files'
        foreach ($l in [IO.File]::ReadAllLines($list) | Where-Object { $_ }) {
            $w, $to = $l -split "`t"
            $homes += [pscustomobject]@{ Name = Split-Path $w -Leaf; Folder = Join-Path $Backup $to; App = Join-Path $Backup "Other files\*\$w\AppData" }
        }
    }
    foreach ($h in Get-ChildItem -Path (Join-Path $Backup "$top\*\Users\*") -Directory -Force -ErrorAction SilentlyContinue) {
        if ($h.Name -ne 'Public' -and $h.Name -notin @($homes | ForEach-Object { $_.Name })) { $homes += [pscustomobject]@{ Name = $h.Name; Folder = $h.FullName; App = Join-Path $h.FullName 'AppData' } }
    }
    $homes = @($homes | Where-Object { (-not $User -or $_.Name -eq $User) -and (Test-Path -LiteralPath $_.Folder) })
    if (-not $homes) { Die 'No user folders in this backup.' }
    Section 'Whose files?'
    if (-not $Desktop) { $Desktop = if ($TargetProfile -eq $env:USERPROFILE) { [Environment]::GetFolderPath('Desktop') } else { Join-Path $TargetProfile 'Desktop' } }
    $old = Join-Path $Desktop 'OLD FILES'; $shortcut = $null
    if ($Desktop -match '\\OneDrive[^\\]*(\\|$)') {
        # OneDrive backs up this desktop. Putting everything there would upload it all and could fill the account.
        $old = Join-Path $TargetProfile 'OLD FILES'; $shortcut = Join-Path $Desktop 'OLD FILES.lnk'
    }
    $from = if ($homes.Count -eq 1) { $homes[0] } else { Pick "Restore whose files?" $homes { param($h) $h.Name } }
    Say "   $($from.Name)  ->  $old" White
    if ($shortcut) { Say '   OneDrive syncs this desktop, so the folder goes next to it with a shortcut on the desktop. Nothing gets uploaded.' }
    if (-not (Ask 'Start?' $true)) { return }

    Section 'Copying'
    # The marker means an earlier restore was cut off, so files that differ are half copies: replace them.
    # Without it, leave whatever is already there alone (/XC /XN /XO).
    $marker = Join-Path $old 'RESTORE NOT FINISHED.txt'
    $keep = if (Test-Path -LiteralPath $marker) { @() } else { '/XC', '/XN', '/XO' }
    [void](New-Item -ItemType Directory -Force $old)
    Remove-Item -LiteralPath (Join-Path $old 'Restore problems.txt') -ErrorAction SilentlyContinue
    Set-Content -LiteralPath $marker 'The restore was cut off. Run Start-Restore.cmd again.'
    robocopy $from.Folder $old /E /COPY:DAT /DCOPY:T $keep /XJ /XD (Join-Path $from.Folder 'AppData') /XF desktop.ini 'ntuser.*' /XX /R:2 /W:2 /MT:8 /NJH /NJS /NDL /NP
    if ($LASTEXITCODE -ge 8) { Warn 'Some files did not copy. The check below will name them.' }
    Remove-Item -LiteralPath $marker
    if ($shortcut) {
        [void](New-Item -ItemType Directory -Force $Desktop)
        $l = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut); $l.TargetPath = $old; $l.Save()
    }

    Section 'Checking'
    $check = New-Object HonestBackup.ListChecker
    $prefix = $from.Folder.Substring($Backup.Length + 1).Replace('\', '/') + '/'
    foreach ($l in [IO.File]::ReadLines((Join-Path $Backup 'SHA256SUMS.txt'))) {
        $p = $l.Substring(66)
        if (-not $p.StartsWith($prefix)) { continue }
        $rest = $p.Substring($prefix.Length)
        if ($rest -like 'AppData/*' -or $rest -match '(^|/)(desktop\.ini|ntuser\.[^/]*)$') { continue }
        $check.Paths.Add((Join-Path $old $rest.Replace('/', '\'))); $check.Hashes.Add($l.Substring(0, 64))
    }
    Watch-Worker $check 0 { 0 } { '{0:N0} of {1:N0} files checked ' -f $check.Done, $check.Paths.Count }
    if ($check.Failed.Count) {
        Write-Host "   $($check.Failed.Count) files are missing or differ from the backup:" -ForegroundColor Red
        $check.Failed | Select-Object -First 20 | ForEach-Object { Say "     $_" Red }
        $list = Join-Path $old 'Restore problems.txt'; $check.Failed | Set-Content -Encoding UTF8 -LiteralPath $list; Say "   Full list: $list"
    } else { Good ('All {0:N0} restored files match the backup.' -f $check.Paths.Count) }

    Section 'Browsers'
    $ff = @(Get-ChildItem -Path (Join-Path $from.App 'Roaming\Mozilla\Firefox\Profiles\*') -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'places.sqlite') })
    if ($ff -and (Ask 'Restore the Firefox profile (bookmarks, passwords, add-ons)?' $true)) {
        $one = if ($ff.Count -eq 1) { $ff[0] } else { Pick 'Which profile?' $ff { param($d) "$($d.Name), last used $((Get-Item -LiteralPath (Join-Path $d.FullName 'places.sqlite')).LastWriteTime)" } }
        Restore-Firefox $one.FullName
    }
    $bk = Join-Path $Backup 'Browsers'
    foreach ($f in Get-ChildItem -LiteralPath $bk -Filter '*bookmarks.html' -ErrorAction SilentlyContinue) { Say "   Bookmarks: $($f.FullName)" }
    Say '   Chrome, Edge, Brave: Bookmarks menu > Import. Their passwords are not in the backup.'

    $wdir = Join-Path $Backup 'Wi-Fi'
    if (Test-Path -LiteralPath $wdir) {
        Section 'Wi-Fi networks'
        $w = Import-Wifi $wdir
        if ($w.Added) { Good "$($w.Added.Count) added. This PC joins them by itself when in range." }
        if ($w.Failed) { Warn "Not added: $($w.Failed -join ', '). Install the Wi-Fi driver, then run this restore again." }
        elseif (Ask 'Delete the plain-text Wi-Fi passwords from the backup now?' $false) { Remove-Item -LiteralPath $wdir -Recurse -Force; Good 'Deleted.' }
    }

    Section 'Not restored automatically'
    Say '   App settings (AppData), if you saved them, stay in the backup. Also look at:'
    Get-ChildItem -Path (Join-Path $Backup "$top\*\*"), (Join-Path $Backup "$top\*\Users\Public") -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'Users' -and $_.Parent.Name -ne 'Public' } | ForEach-Object { Say "     $($_.FullName)" }
    if (Test-Path -LiteralPath (Join-Path $Backup 'Reports\winget-apps.json')) { Say "   Reinstall apps: winget import -i `"$(Join-Path $Backup 'Reports\winget-apps.json')`" --ignore-unavailable" }
    if ($Unattended) { exit [int]($check.Failed.Count -gt 0) }
}
catch { Write-Host "`n   $($_.Exception.Message)" -ForegroundColor Red; if ($Unattended) { exit 1 } }
finally { if ('HonestBackup.KeepAwake' -as [type]) { [HonestBackup.KeepAwake]::Stop() } }
