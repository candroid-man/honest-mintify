#Requires -Version 5.1
<#
.SYNOPSIS
  Puts a backup made by Backup.ps1 into the signed-in user's folders on a fresh Windows, and checks it.
.DESCRIPTION
  Existing files are never overwritten. AppData, other drives and folders outside the user's own
  are not restored automatically; they are listed so you can copy what is needed.
#>
[CmdletBinding()]
param([string]$Backup, [string]$User, [string]$TargetProfile = $env:USERPROFILE, [switch]$Unattended)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib\Common.ps1"
. "$PSScriptRoot\lib\Wifi.ps1"
if (-not $Backup) { $Backup = Split-Path $PSScriptRoot }   # not a param default: PowerShell 5.1 leaves $PSScriptRoot empty there

function Get-TargetFolder([string]$Name) {
    # Windows may have moved Documents, Desktop or Pictures (for example into OneDrive).
    if ($TargetProfile -eq $env:USERPROFILE) {
        $known = @{ Desktop = 'Desktop'; Documents = 'MyDocuments'; Pictures = 'MyPictures'; Music = 'MyMusic'; Videos = 'MyVideos' }[$Name]
        if ($known) { return [Environment]::GetFolderPath($known) }
    }
    # Kept apart so the new OneDrive does not start uploading or merging old files by itself.
    if ($Name -like 'OneDrive*') { $Name = "Restored $Name" }
    Join-Path $TargetProfile $Name
}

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
    Copy-Item -LiteralPath $to -Destination "$to.before-restore" -Recurse -Force
    robocopy $From $to /E /R:1 /W:1 /XF compatibility.ini parent.lock /NJH /NJS /NDL /NP /NFL | Out-Null
    if ($LASTEXITCODE -ge 8) { Warn "Firefox profile did not copy completely. The original is in $to.before-restore" } else { Good 'Firefox bookmarks, passwords and settings are back.' }
}

try {
    Say "`n  Honest Repair - restore to Windows`n" Cyan
    if (-not (Test-Path -LiteralPath (Join-Path $Backup 'SHA256SUMS.txt'))) { Die "$Backup is not a finished backup." }
    Import-Core
    [HonestBackup.KeepAwake]::Start()

    $homes = @(Get-ChildItem -Path (Join-Path $Backup 'Files\*\Users\*') -Directory -Force | Where-Object { $_.Name -ne 'Public' -and (-not $User -or $_.Name -eq $User) })
    if (-not $homes) { Die 'No user folders in this backup.' }
    Section 'Whose files?'
    $from = if ($homes.Count -eq 1) { $homes[0] } else { Pick "Restore into $TargetProfile from" $homes { param($h) $h.Name } }
    Say "   $($from.Name)  ->  $TargetProfile" White
    if (-not (Ask 'Start?' $true)) { return }

    Section 'Copying'
    $map = @{}
    foreach ($d in Get-ChildItem -LiteralPath $from.FullName -Directory -Force | Where-Object Name -ne 'AppData') {
        $to = Get-TargetFolder $d.Name; $map[$d.Name] = $to
        Say "   $($d.Name) -> $to" White
        # /XC /XN /XO: leave anything that already exists alone
        robocopy $d.FullName $to /E /COPY:DAT /DCOPY:T /XC /XN /XO /XJ /XF desktop.ini /R:2 /W:2 /MT:8 /NJH /NJS /NDL /NP
        if ($LASTEXITCODE -ge 8) { Warn "Some files in $($d.Name) did not copy. The check below will name them." }
    }

    Section 'Checking'
    $check = New-Object HonestBackup.ListChecker
    $drive = $from.Parent.Parent.Name
    $prefix = "Files/$drive/Users/$($from.Name)/"
    foreach ($l in [IO.File]::ReadLines((Join-Path $Backup 'SHA256SUMS.txt'))) {
        $p = $l.Substring(66)
        if (-not $p.StartsWith($prefix)) { continue }
        $rest = $p.Substring($prefix.Length); $cut = $rest.IndexOf('/')
        if ($cut -lt 1 -or -not $map.ContainsKey($rest.Substring(0, $cut)) -or $rest -like '*/desktop.ini') { continue }
        $check.Paths.Add($map[$rest.Substring(0, $cut)] + $rest.Substring($cut).Replace('/', '\')); $check.Hashes.Add($l.Substring(0, 64))
    }
    Watch-Worker $check 0 { 0 } { '{0:N0} of {1:N0} files checked ' -f $check.Done, $check.Paths.Count }
    if ($check.Failed.Count) {
        Write-Host "   $($check.Failed.Count) files are missing or differ from the backup:" -ForegroundColor Red
        $check.Failed | Select-Object -First 20 | ForEach-Object { Say "     $_" Red }
        $list = Join-Path $TargetProfile 'Restore problems.txt'; $check.Failed | Set-Content -Encoding UTF8 -LiteralPath $list; Say "   Full list: $list"
    } else { Good ('All {0:N0} restored files match the backup.' -f $check.Paths.Count) }

    Section 'Browsers'
    $ff = @(Get-ChildItem -LiteralPath (Join-Path $from.FullName 'AppData\Roaming\Mozilla\Firefox\Profiles') -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'places.sqlite') })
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
    Say '   App settings (AppData) stay in the backup. Also look at:'
    Get-ChildItem -LiteralPath (Join-Path $Backup "Files\$drive") -Force | Where-Object { $_.Name -ne 'Users' } | ForEach-Object { Say "     $($_.FullName)" }
    Get-ChildItem -LiteralPath (Join-Path $Backup 'Files') -Directory | Where-Object Name -ne $drive | ForEach-Object { Say "     $($_.FullName)" }
    if (Test-Path -LiteralPath (Join-Path $Backup 'Reports\winget-apps.json')) { Say "   Reinstall apps: winget import -i `"$(Join-Path $Backup 'Reports\winget-apps.json')`" --ignore-unavailable" }
    if ($Unattended) { exit [int]($check.Failed.Count -gt 0) }
}
catch { Write-Host "`n   $($_.Exception.Message)" -ForegroundColor Red; if ($Unattended) { exit 1 } }
finally { if ('HonestBackup.KeepAwake' -as [type]) { [HonestBackup.KeepAwake]::Stop() } }
