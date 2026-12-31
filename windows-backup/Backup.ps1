#Requires -Version 5.1
<#
.SYNOPSIS
  Backs up a customer's Windows PC before a wipe, then checks every single file.
.DESCRIPTION
  Start it with Start-Backup.cmd from the USB drive. Options are only needed for special cases.
.PARAMETER Destination
  Folder to back up into. Without it you pick a drive from a list.
.PARAMETER Quick
  Only copy the main folders and check them. No app list, browsers or Wi-Fi. Start-Quick-Copy.cmd uses this.
.PARAMETER Everything
  Save every person and every folder found, not only the main folders. Asks nothing about them.
.PARAMETER SourceRoot
  For testing: treat this folder as if it were the whole C: drive.
#>
[CmdletBinding()]
param([string]$Destination, [string]$Customer, [switch]$Quick, [switch]$Everything, [switch]$Unattended, [string]$SourceRoot)

$ErrorActionPreference = 'Stop'
foreach ($f in 'Common', 'Rules', 'Protect', 'Browsers', 'Apps', 'Wifi') { . "$PSScriptRoot\lib\$f.ps1" }

$Version = '1.0'
$Problems = New-Object Collections.ArrayList    # any of these means: do not wipe
$Notes    = New-Object Collections.ArrayList    # read these before wiping
$SysDrive = $env:SystemDrive
$exit = 1; $guard = $null; $Root = $null; $homes = @(); $dups = @(); $copying = $false

function Get-Drives {
    foreach ($v in Get-Volume | Where-Object DriveLetter) {
        $part = Get-Partition -DriveLetter $v.DriveLetter -ErrorAction SilentlyContinue
        if (-not $part) { continue }   # Google Drive and similar pretend drives have no partition
        $disk = Get-Disk -Number $part.DiskNumber -ErrorAction SilentlyContinue
        [pscustomobject]@{ Letter = "$($v.DriveLetter):"; Label = $v.FileSystemLabel; FS = $v.FileSystem; Size = $v.Size; Free = $v.SizeRemaining
            Disk = $part.DiskNumber; Bus = [string]$disk.BusType; Model = $disk.FriendlyName }
    }
}

# Which folder on the PC each part of Files came from. The restore reads this too.
function Get-PeopleList { (@($homes | ForEach-Object { "$($_.From)`t$($_.To)" }) -join "`n") + "`n" }
# Continuing with other people chosen, or a backup from before this list existed, would mix two folder layouts.
function Test-SamePeople([string]$Folder) {
    $p = Join-Path $Folder 'Reports\People.txt'
    (Test-Path -LiteralPath $p) -and [IO.File]::ReadAllText($p) -eq (Get-PeopleList)
}

function Get-Unfinished([string]$Folder) {
    Get-ChildItem -LiteralPath $Folder -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like "*_$($env:COMPUTERNAME)_*" -and ($_.Name -like '*_main-folders') -eq [bool]$Quick -and (Test-Path -LiteralPath (Join-Path $_.FullName 'RESULT - NOT FINISHED.txt')) -and (Test-SamePeople $_.FullName) } | ForEach-Object { $_.FullName }
}

# Can this drive hold what the scan found? $Resume is an unfinished backup on it, whose files need no extra room.
function Test-Fit($Drive, [string]$Resume) {
    $r = [pscustomobject]@{ Ok = $false; Short = $false; Need = 0; Text = '' }
    if (-not $Drive.FS) { $r.Text = 'is locked or not formatted'; return $r }
    $cluster = [math]::Max([long]4096, [long](Get-CimInstance Win32_Volume -Filter "DriveLetter='$($Drive.Letter)'").BlockSize)
    $free = (New-Object IO.DriveInfo $Drive.Letter).AvailableFreeSpace
    $r.Need = [long]($scan.Needed($cluster) * 1.02) + 1GB     # 2% and 1 GB to spare
    if ($Resume) { $r.Need -= [HonestBackup.Util]::AlreadyCopied($scan.Files, $Resume, $cluster) }
    if ($Drive.FS -like 'FAT*' -and $scan.LargestFile -ge 4GB - 1) { $r.Text = "is $($Drive.FS), which cannot hold files of 4 GB or more, and this PC has one of $(Size $scan.LargestFile). Reformat it as exFAT (this erases it)" }
    elseif ($r.Need -gt $free) { $r.Short = $true; $r.Text = "is too small: the backup needs $(Size $r.Need), so it is $(Size ($r.Need - $free)) short" }
    else { $r.Ok = $true; $r.Text = "it fits, needs $(Size ([math]::Max([long]0, $r.Need))) of $(Size $free) free$(if ($Resume) { ' (continuing an unfinished backup)' })" }
    $r
}

function Show-Biggest {
    Say '   Biggest folders on this PC:'
    foreach ($x in [HonestBackup.Util]::Largest($scan.Files, 4, 12)) { Say ('     {0,10}  {1}' -f (Size $x.Value), $x.Key) }
}

# robocopy hands on the hidden mark of a folder, and the top of every drive has one. File Explorer then shows
# the backup as empty, as if nothing had been copied.
function Show-Copies { foreach ($d in 'Files', 'Other files') { [HonestBackup.Util]::Unhide([HonestBackup.Util]::Long((Join-Path $Root $d))); $f = Get-Item -LiteralPath (Join-Path $Root $d) -Force -ErrorAction SilentlyContinue; if ($f) { $f.Attributes = 'Directory' } } }

# Shows what is outside the main folders, and marks what should come along after all.
function Select-Extras($People) {
    $all = @($scan.Extras | Where-Object { $_.Count + $_.Unread -gt 0 } | ForEach-Object {
        $x = $_; $l = Get-ExtraLabel $x.Path $People
        if ($l -eq $Precious['AppData\Local\Microsoft\Outlook']) {
            $l = if (@($scan.Files | Where-Object { [object]::ReferenceEquals($_.Extra, $x) -and $_.Rel -like '*.pst' }).Count) { 'Outlook email that exists only on this PC (.pst)' } else { 'Outlook copy of an online mailbox (.ost), normally downloads again' }
        }
        if ($x.Media) { $l = "no pictures, music or videos in it, only files like $($x.Sample)" }
        [pscustomobject]@{ X = $x; Label = $(if ($x.Unread) { "$l (parts could not be read)".Trim() } else { $l }); First = $x.Media -or $l -in $Precious.Values -or $l -like 'Outlook email*' }
    } | Sort-Object { -not $_.First }, { -$_.X.Bytes })
    if (-not $all) { return }
    if ($Everything) { foreach ($e in $all) { $e.X.Keep = $true }; return }
    $show = 15
    while ($true) {
        Write-Host ''; Say '   LEFT OUT unless you add it. A wipe erases all of this:' Yellow
        $rows = @($all | Select-Object -First $show); $rest = @($all | Select-Object -Skip $show)
        for ($i = 0; $i -lt $rows.Count; $i++) { Say ('   {0,3}) {1,9}  {2}  {3}' -f ($i + 1), (Size $rows[$i].X.Bytes), $rows[$i].X.Path, $rows[$i].Label) $(if ($rows[$i].First) { 'Yellow' } else { 'Gray' }) }
        if ($rest) { Say ('        {0,9}  in {1} smaller folders' -f (Size ($rest | ForEach-Object { $_.X.Bytes } | Measure-Object -Sum).Sum), $rest.Count) }
        if ($Unattended) { return }
        $a = (Read-Host "   ? Press Enter to leave all of it out. To add some, type their numbers, like 1 3 (all = add everything$(if ($rest) { ', more = show the smaller ones' }))").Trim()
        if ($a -eq '') { return }
        if ($a -eq 'all') { foreach ($e in $all) { $e.X.Keep = $true }; return }
        if ($a -eq 'more') { $show = $all.Count; continue }
        $n = @($a -split '[\s,]+' | Where-Object { $_ }); $bad = @($n | Where-Object { $_ -notmatch '^\d{1,6}$' -or [int]$_ -lt 1 -or [int]$_ -gt $rows.Count })
        if ($bad) { Warn "Not understood: $($bad -join ' '). Nothing was added yet."; continue }
        foreach ($k in $n) { $rows[[int]$k - 1].X.Keep = $true; Good "Added $($rows[[int]$k - 1].X.Path)" }
        return
    }
}

try {
    Assert-Admin
    Say "`n  Honest Repair - $(if ($Quick) { 'quick copy of the main folders' } else { 'pre-wipe backup' }) $Version`n" Cyan
    try { Import-Core } catch { Die "The copy engine could not start: $($_.Exception.Message)" }
    Stop-Protection     # cleans up after a run that was cut short

    # ---------------------------------------------------------------- what to save
    $drives = @(Get-Drives); $sys = $drives | Where-Object Letter -eq $SysDrive; $here = $PSScriptRoot.Substring(0, 2); $target = $null
    if ($Destination) {
        $Destination = [IO.Path]::GetFullPath($Destination)
        $target = $drives | Where-Object Letter -eq $Destination.Substring(0, 2)
        if (-not $target) { Die "$Destination is not on a local or USB drive." }
        if ($target.Disk -eq $sys.Disk -and -not $SourceRoot) { Die "$($target.Letter) is on the same physical disk as Windows. Wiping would destroy the backup." }
        if (-not $target.FS) { Die "$($target.Letter) is locked or not formatted." }
    }
    $roots = @(); $declined = @()
    if ($SourceRoot) { $roots += @{ Name = 'C'; Live = $SourceRoot.TrimEnd('\') + '\'; Drive = $SourceRoot.Substring(0, 2) } }
    else {
        $roots += @{ Name = $SysDrive[0]; Live = "$SysDrive\"; Drive = $SysDrive }
        foreach ($d in $drives | Where-Object { $_.Letter -ne $SysDrive -and $_.Disk -ne $target.Disk -and $_.Bus -ne 'USB' -and $_.FS }) {
            if ($Quick) { $declined += $d; continue }
            if (Ask "This PC also has drive $($d.Letter) $($d.Label) ($(Size ($d.Size - $d.Free)) used). Back it up too?" $true) { $roots += @{ Name = $d.Letter[0]; Live = "$($d.Letter)\"; Drive = $d.Letter } }
            else { $declined += $d }
        }
    }

    # ---------------------------------------------------------------- whose files
    $live = $roots[0].Live
    $people = @(Get-People $live ([bool]$SourceRoot)); $chosen = @($people | Where-Object { $_.Account -or $Everything })
    if (-not $chosen) { $chosen = $people }      # no account matches a folder: better too much than nothing
    if ($chosen.Count -gt 1 -and -not $Everything -and -not $Unattended) {
        Section 'Whose files?'
        $list = @($chosen | Sort-Object { if ($_.Used) { -$_.Used.Ticks } else { 0 } })
        for ($i = 0; $i -lt $list.Count; $i++) { Say "   $($i + 1)) $($list[$i].Name)$(if ($list[$i].Used) { "  (last used $($list[$i].Used.ToString('yyyy-MM-dd')))" })" }
        while ($true) {
            $a = (Read-Host '   ? Press Enter to save everyone, or type the numbers to save, like 1 2').Trim(); if ($a -eq '' -or $a -eq 'all') { break }
            $n = @($a -split '[\s,]+' | Where-Object { $_ })
            if (@($n | Where-Object { $_ -notmatch '^\d{1,4}$' -or [int]$_ -lt 1 -or [int]$_ -gt $list.Count })) { Warn "Please type numbers from 1 to $($list.Count)."; continue }
            $chosen = @($n | Select-Object -Unique | ForEach-Object { $list[[int]$_ - 1] }); break
        }
    }
    # One person's folders go straight into Files. Several people each get their own folder in it, or their Desktops would mix.
    $homes = @($chosen | Sort-Object Name | ForEach-Object { [pscustomobject]@{ From = "Users\$($_.Name)"; To = $(if ($chosen.Count -eq 1) { 'Files' } else { "Files\$($_.Name)" }) } })
    # Documents, Desktop and so on can be moved. Follow them on this drive, and warn when they are somewhere not being saved.
    $moved = @(); $folders = @(); $known = [ordered]@{ 'Desktop' = 'Desktop'; 'Personal' = 'Documents'; 'My Pictures' = 'Pictures'; 'My Music' = 'Music'; 'My Video' = 'Videos'; '{374DE290-123F-4565-9164-39C4925E467B}' = 'Downloads' }
    foreach ($p in $chosen | Where-Object { $_.Sid }) {
        $k = [Microsoft.Win32.Registry]::Users.OpenSubKey("$($p.Sid)\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"); if (-not $k) { continue }
        foreach ($n in $known.Keys) {
            $v = ([string]$k.GetValue($n, '', 'DoNotExpandEnvironmentNames')) -ireplace '^%USERPROFILE%', $p.FullName.Replace('$', '$$')
            if (-not $v -or $v -like '%*') { continue }
            if ($v.StartsWith($live, 'OrdinalIgnoreCase')) {
                $rel = $v.Substring($live.Length).TrimEnd('\'); $moved += $rel; $own = "Users\$($p.Name)"
                # Only a folder that is clearly this person's takes the place of the usual one: not C: itself, a whole user folder, another person's, or another main folder.
                if (-not $rel -or $rel -eq 'Users' -or ($rel -like 'Users\*' -and -not $rel.StartsWith("$own\", 'OrdinalIgnoreCase')) -or $rel -like 'Users\*\AppData*' -or $rel -in @($known.Values | ForEach-Object { "$own\$_" }) -or $rel -in @($folders | ForEach-Object { $_.From }) -or -not (Test-Path -LiteralPath $v)) { continue }
                $to = ($homes | Where-Object From -eq $own).To
                $folders += [pscustomobject]@{ From = $rel; To = "$to\$($known[$n])"; Usual = "$own\$($known[$n])"; Old = "$to\$($known[$n]) (old, not in use)" }
            }
            elseif (-not ($roots | Where-Object { $v.StartsWith($_.Live, 'OrdinalIgnoreCase') })) { [void]$Notes.Add("The '$n' folder of $($p.Name) lives at $v, which was NOT backed up.") }
        }
    }

    # ---------------------------------------------------------------- health checks
    Section 'Checking this PC'
    foreach ($d in Get-PhysicalDisk -ErrorAction SilentlyContinue) {
        if ($d.HealthStatus -ne 'Healthy') {
            Warn "Drive '$($d.FriendlyName)' reports: $($d.HealthStatus). It may be failing."
            [void]$Notes.Add("Drive '$($d.FriendlyName)' reports $($d.HealthStatus). Consider replacing it instead of reinstalling onto it.")
            if (-not (Ask 'A long copy can finish off a dying drive; cloning it first is safer. Carry on anyway?' $false)) { Die 'Stopped so the drive can be cloned first.' }
        }
    }
    if ((Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -and
        -not (Ask 'Windows is waiting to restart for an update. Restarting first is safest. Carry on without restarting?' $true)) { Die 'Restart the PC, then run this again.' }
    while (-not $Unattended -and @(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Where-Object BatteryStatus -eq 1)) {
        if (Ask 'Running on battery. Plug in the charger. Continue on battery anyway?' $false) { break }
    }
    $guard = Start-Protection
    Good 'Sleep, lid close and Windows Update are on hold until this finishes.'

    # ---------------------------------------------------------------- snapshot and scan
    Section 'Measuring what is on this PC'
    $scan = New-Object HonestBackup.Scanner
    foreach ($r in $roots) {
        $s = New-Object HonestBackup.Source; $s.Name = [string]$r.Name; $s.Live = $r.Live; $s.RoboRoot = $r.Live; $s.System = $r.Live -eq $live
        if ($s.System) { foreach ($h in $homes) { $s.AddHome($h.From, $h.To) }; foreach ($h in $folders) { $s.AddFolder($h.From, $h.To); $s.AddFolder($h.Usual, $h.Old) } }
        $snap = New-Snapshot $r.Drive $guard
        if ($snap) { $below = $r.Live.Substring(3); $s.Snap = $snap.Device + $below; $s.RoboRoot = Join-Path $snap.Link $below; Good "$($r.Drive) frozen, so files in use are copied too." }
        else { [void]$Notes.Add("$($r.Drive) was copied without a snapshot. Files that were open may be listed as problems.") }
        $scan.Sources.Add($s)
    }
    $rules = Get-MainRules $chosen $moved $Quick
    $scan.MainOnly = $Quick
    $scan.SetMain($rules.Main, $rules.Extra, $GameFolders)
    $scan.SetMedia($rules.Media, $MediaTypes); $scan.SetOld([string[]]@($folders | ForEach-Object { $_.Usual }))
    $scan.SetRules($SkipFolders, $DataOnlyFolders, $KeepFolders, $SkipFiles, $DataTypes, $(if ($SourceRoot) { $Destination } else { $null }))
    Watch-Worker $scan 0 { 0 } { '{0:N0} files, {1} ' -f $scan.Count, (Size $scan.Bytes) }
    if (-not $Quick) { Select-Extras $people }
    if ($Everything) { foreach ($x in $scan.Extras | Where-Object { $_.Count + $_.Unread }) { $x.Keep = $true } }
    $scan.DropExtras()
    if ($scan.Files | Where-Object { $_.Rel -like '*\Users\*\OneDrive*\*' } | Select-Object -First 1) {
        $dedupe = New-Object HonestBackup.Deduper; $dedupe.Scan = $scan
        $dedupe.Homes = [string[]]@($homes | ForEach-Object { $_.From }); $dedupe.Real = [string[]]@($moved | Where-Object { $_ })
        Watch-Worker $dedupe 0 { 0 } { 'comparing OneDrive with the user folder, {0} read ' -f (Size $dedupe.BytesRead) }
        $dups = $dedupe.Found
        if ($dups.Count) { Good ('{0:N0} OneDrive files ({1}) are identical to one in the user folder, so they are saved once.' -f $dups.Count, (Size $dedupe.Saved)) }
    }
    if ($Quick) { [void]$Notes.Add('Only the main folders were copied. Everything else on this PC would be gone after a wipe.') }
    $out = @($scan.Extras | Where-Object { -not $_.Keep -and -not $_.Media -and $_.Count + $_.Unread -gt 0 } | Sort-Object { $p = $_.Path; -not ($Precious.Keys | Where-Object { $p -like "*\Users\*\$_" }) }, { -$_.Bytes })
    foreach ($x in $scan.Extras | Where-Object { $_.Media -and -not $_.Keep -and $_.Count }) {
        [void]$Notes.Add("LEFT OUT: $($x.Path) has no pictures, music or videos in it, but it does have $($x.Count) other file$(if ($x.Count -gt 1) { 's' }) ($(Size $x.Bytes)), such as $($x.Sample).")
    }
    if ($out -and -not $Quick) {
        $names = @($out | Select-Object -First 6 | ForEach-Object { "$($_.Path) ($(Size $_.Bytes))" }) -join ', '
        [void]$Notes.Add("LEFT OUT, and gone after a wipe: $names$(if ($out.Count -gt 6) { ", and $($out.Count - 6) smaller folders" }). See Reports\Left out on purpose.csv.")
    }
    foreach ($p in $scan.Problems) { [void]$Problems.Add("$($p.Path): $($p.Reason)") }
    $cloudBytes = ($scan.CloudOnly | Measure-Object Size -Sum).Sum
    Good ('{0:N0} files to save, {1}.' -f $scan.Count, (Size $scan.Bytes))
    if ($scan.CloudOnly.Count) {
        Warn ('{0:N0} files ({1}) exist only in OneDrive or another cloud and are not on this PC. They are left alone and listed in the report.' -f $scan.CloudOnly.Count, (Size $cloudBytes))
        [void]$Notes.Add(('{0:N0} files ({1}) are online-only and are NOT in this backup. Make sure the customer can sign in to that cloud account. See Reports\Cloud-only files.csv.' -f $scan.CloudOnly.Count, (Size $cloudBytes)))
    }
    if ($scan.Links.Count -le 3) { foreach ($l in $scan.Links) { [void]$Notes.Add("$($l.Path) is a link to another location. Check that the real folder was backed up.") } }
    else { [void]$Notes.Add("$($scan.Links.Count) links to other locations were not followed. Check that the real folders were backed up. See Reports\Links.csv.") }
    $clash = [HonestBackup.Util]::Clash($scan.Files); if ($clash) { Die "Two files would get the same place in the backup: $clash. Nothing was copied." }
    if (-not $scan.Count) { Die 'No files were found to back up.' }

    # ---------------------------------------------------------------- where to, and does it fit?
    Section 'Where to save it'
    $sourceDisks = @($drives | Where-Object { $_.Letter -in @($roots | ForEach-Object { $_.Drive }) } | ForEach-Object { $_.Disk })
    $shownBig = $false
    while ($true) {
        $picked = $target
        if (-not $picked) {
            # Every drive is measured against the files just found, so one that is too small can never be picked.
            $choices = @(Get-Drives | Where-Object { $_.Disk -ne $sys.Disk -and $_.Disk -notin $sourceDisks -and $_.Size -gt 1GB } | Sort-Object { $_.Letter -ne $here }, Letter)
            $good = @()
            foreach ($d in $choices) {
                $unfinished = @(Get-Unfinished "$($d.Letter)\Backups")
                $fit = @(@($null) + $unfinished | ForEach-Object { Test-Fit $d $_ } | Sort-Object { -not $_.Ok }, Need)[0]
                $name = "$($d.Letter) $($d.Label)  $($d.Model)$(if ($d.Letter -eq $here) { ' (this USB)' })  $(Size $d.Free) free"
                if ($fit.Ok) { $good += $d; Write-Host "   $($good.Count)) $name" -NoNewline; Write-Host "  - $($fit.Text)" -ForegroundColor Green }
                else { Write-Host "   -  $name" -NoNewline -ForegroundColor DarkGray; Write-Host "  - $($fit.Text)" -ForegroundColor Yellow }
            }
            if ($good) {
                if ($Unattended) { $picked = $good[0] }
                else {
                    $a = (Read-Host "   ? Type $(if ($good.Count -eq 1) { '1' } else { "a number from 1 to $($good.Count)" }) and press Enter to save there (r = look for drives again, q = quit)").Trim()
                    $n = 0
                    if ($a -eq 'q') { Die 'You chose to quit. Nothing was copied.' }
                    if ([int]::TryParse($a, [ref]$n) -and $n -ge 1 -and $n -le $good.Count) { $picked = $good[$n - 1] } else { continue }
                }
            } else {
                Warn $(if ($choices) { 'None of these drives can hold this backup.' } else { 'No USB or other drive found to save to. A drive you chose to back up cannot also hold the backup.' })
                if ($choices -and -not $shownBig) { Show-Biggest; $shownBig = $true }
                if ($Unattended) { Die 'No drive to save to. Nothing was copied.' }
                if ((Read-Host '   ? Plug in another drive, then press Enter to look again (q = quit)').Trim() -eq 'q') { Die 'You chose to quit. Nothing was copied.' }
                continue
            }
        }
        $folder = if ($Destination) { $Destination } else { "$($picked.Letter)\Backups" }
        $resume = $null
        foreach ($o in @(Get-Unfinished $folder)) { if (Ask "Continue the unfinished backup '$(Split-Path $o -Leaf)'?" $true) { $resume = $o; break } }
        $fit = Test-Fit $picked $resume
        if ($fit.Ok) { break }
        if ($target -or $Unattended) { if ($fit.Short) { Show-Biggest }; Die "$($picked.Letter) $($fit.Text). Nothing was copied." }
        Warn "$($picked.Letter) $($fit.Text)."
    }
    $target = $picked; $Destination = $folder
    $had = if ($resume) { [HonestBackup.Util]::AlreadyCopied($scan.Files, $resume, 1) } else { 0 }
    Good "Saving to $($target.Letter) $($target.Label): $($fit.Text)."

    if (-not $resume) {
        if (-not $Customer) { $Customer = if ($Unattended) { 'Customer' } else { Read-Host '   ? Type the customer name or ticket number, then press Enter' } }
        $Customer = SafeName $Customer; if (-not $Customer) { $Customer = 'Customer' }
    } else { $Customer = (Split-Path $resume -Leaf) -replace "_$([regex]::Escape($env:COMPUTERNAME))_.*$" }
    $Root = if ($resume) { $resume } else { Join-Path $Destination ('{0}_{1}_{2:yyyy-MM-dd_HHmm}{3}' -f $Customer, $env:COMPUTERNAME, (Get-Date), $(if ($Quick) { '_main-folders' })) }
    $FilesDir = Join-Path $Root 'Files'; $OtherDir = Join-Path $Root 'Other files'; $Reports = Join-Path $Root 'Reports'; $BrowserDir = Join-Path $Root 'Browsers'

    foreach ($d in $declined | Where-Object Disk -ne $target.Disk) { [void]$Notes.Add("Drive $($d.Letter) $($d.Label) was NOT backed up$(if (-not $Quick) { ' (your choice)' }). Do not wipe it.") }
    if (-not $SourceRoot) {
        foreach ($p in Get-Partition | Where-Object { -not $_.DriveLetter -and $_.Type -eq 'Basic' -and $_.DiskNumber -ne $target.Disk -and $_.Size -gt 2GB }) {
            [void]$Notes.Add("Disk $($p.DiskNumber) has a $(Size $p.Size) partition without a drive letter. It was NOT backed up; look inside before wiping.")
        }
    }
    foreach ($e in Get-CimInstance -Namespace root\cimv2\Security\MicrosoftVolumeEncryption -ClassName Win32_EncryptableVolume -ErrorAction SilentlyContinue) {
        if ($e.ProtectionStatus -eq 2 -and $e.DriveLetter -ne $target.Letter) { [void]$Problems.Add("Drive $($e.DriveLetter) is locked by BitLocker and could not be read.") }
        if ($e.ProtectionStatus -eq 1 -and $e.DriveLetter -eq $target.Letter) { [void]$Notes.Add("The backup drive uses BitLocker. Linux Mint will ask for its password or recovery key.") }
    }

    # ---------------------------------------------------------------- reports and browsers
    foreach ($d in @($FilesDir, $Reports) + @(if (-not $Quick) { $BrowserDir })) { [void](New-Item -ItemType Directory -Force $d) }
    Get-ChildItem -LiteralPath $Root -Filter 'RESULT - *.txt' | Remove-Item
    "This backup did not finish. DO NOT WIPE THE PC.`r`nRun $(if ($Quick) { 'Start-Quick-Copy.cmd' } else { 'Start-Backup.cmd' }) again with this drive to continue it." | Set-Content -LiteralPath (Join-Path $Root 'RESULT - NOT FINISHED.txt')
    [IO.File]::WriteAllText((Join-Path $Reports 'People.txt'), (Get-PeopleList))
    $scan.CloudOnly | Select-Object Path, Size | Export-Csv (Join-Path $Reports 'Cloud-only files.csv') -NoTypeInformation -Encoding UTF8
    $dups | Select-Object @{ n = 'Not copied'; e = { $_.Path } }, @{ n = 'Identical copy in this backup'; e = { $_.Saved.Dest } }, @{ n = 'Size'; e = { $_.Copy.Size } } | Export-Csv (Join-Path $Reports 'OneDrive duplicates.csv') -NoTypeInformation -Encoding UTF8
    $scan.Links     | Select-Object Path | Export-Csv (Join-Path $Reports 'Links.csv') -NoTypeInformation -Encoding UTF8
    $scan.Skipped   | Select-Object Path, Reason, Size | Export-Csv (Join-Path $Reports 'Left out on purpose.csv') -NoTypeInformation -Encoding UTF8

    if (-not $Quick) {
        Section 'Installed apps'
        try { $apps = @(Export-Apps $Reports); Good "$($apps.Count) apps listed in Reports\Apps.csv." }
        catch { $apps = @(); Warn $_.Exception.Message; [void]$Notes.Add("The app list failed: $($_.Exception.Message)") }

        Section 'Browsers'
        $browsers = @()
        $src = $scan.Sources[0]
        try {
            $browsers = @(Export-Browsers $chosen $src $BrowserDir)
            foreach ($b in $browsers) { Say ("   {0} / {1} / {2}: {3} bookmarks, {4} passwords" -f $b.User, $b.Browser, $b.Profile, $(if ($b.Bookmarks -lt 0) { 'unknown' } else { $b.Bookmarks }), $(if ($b.Logins -lt 0) { 'unknown' } else { $b.Logins })) }
            if (-not $browsers) { Say '   No browser profiles found.' }
        } catch { Warn $_.Exception.Message; [void]$Notes.Add("The browser step failed, so passwords and bookmarks may be missing: $($_.Exception.Message)") }
        $browsers | Select-Object User, Browser, Profile, Bookmarks, Logins, @{ n = 'Passwords saved'; e = { $_.Captured } }, Note | Export-Csv (Join-Path $Reports 'Browsers.csv') -NoTypeInformation -Encoding UTF8
        foreach ($b in $browsers) {
            if ($b.Captured -eq 'NO') { [void]$Notes.Add("PASSWORDS NOT SAVED: $($b.User) / $($b.Browser) / $($b.Profile), $(if ($b.Logins -lt 0) { 'unknown number' } else { $b.Logins }) in the browser. $($b.Note)") }
            if ($b.Bookmarks -lt 0) { [void]$Notes.Add("Bookmarks not converted: $($b.User) / $($b.Browser) / $($b.Profile). The browser's own file is still in the backup.") }
        }

        Section 'Wi-Fi networks'
        try {
            $wifi = Export-Wifi (Join-Path $Root 'Wi-Fi')
            if ($wifi.Saved) { Good "$($wifi.Saved.Count) saved. They reconnect on their own after the restore." } elseif ($wifi.Unsure) { Warn 'Could not tell whether this PC has saved networks.'; [void]$Notes.Add($wifi.Unsure) } elseif (-not $wifi.Missed) { Say '   None on this PC.' }
            foreach ($m in $wifi.Missed) { [void]$Notes.Add("WI-FI NOT SAVED: $m") }
        } catch { Warn $_.Exception.Message; [void]$Notes.Add("Wi-Fi networks were not saved: $($_.Exception.Message)") }
    }

    # ---------------------------------------------------------------- copy
    Section 'Copying (you can leave it alone from here)'
    $copy = New-Object HonestBackup.Copier
    $copy.Jobs = $scan.Jobs; $copy.DestFiles = $Root; $copying = $true; $copy.LogPath = Join-Path $Reports 'Copy log.txt'
    $started = Get-Date
    Watch-Worker $copy $scan.Bytes { $had + $copy.LiveBytes } { '{0:N0}/{1:N0} files ' -f $copy.Files, $scan.Count }
    if ($copy.WorstExit -ge 8) { Warn 'robocopy skipped some files. The next step retries them.' } else { Good 'Copy finished.' }

    # ---------------------------------------------------------------- verify
    Section 'Checking every file against the original'
    $check = New-Object HonestBackup.Verifier
    $check.Files = $scan.Files; $check.DestFiles = $Root
    Watch-Worker $check ($scan.Bytes * 2) { $check.BytesA + $check.BytesB } { if ($check.Repairing) { 'fixing {0:N0} ' -f $check.Recopied } else { '' } }
    [HonestBackup.Util]::WriteSums($scan.Files, (Join-Path $Root 'SHA256SUMS.txt'))
    foreach ($e in $scan.Files) {
        if ($e.Error) { [void]$Problems.Add("$($e.Rel): $($e.Error)") }
        elseif ($e.Vanished) { [void]$Notes.Add("$($e.Rel) was deleted by a program while the backup ran.") }
    }
    # The one copy that was saved has to be the one the OneDrive file was compared with.
    foreach ($d in $dups) { if ($d.Saved.Hash -ne $d.Hash -and -not $d.Saved.Error) { [void]$Problems.Add("$($d.Path) was skipped as a duplicate of $($d.Saved.Rel), but that file changed since. Run the backup again.") } }
    if ($check.Ok + $check.Bad + $check.Vanished -ne $scan.Count) { [void]$Problems.Add('Internal check failed: not every file was accounted for.') }

    Show-Copies; $copying = $false

    # Everything needed for the restore travels with the backup.
    if (-not $Quick) {
        $tools = Join-Path $Root 'Restore tools'
        [void](New-Item -ItemType Directory -Force (Join-Path $tools 'lib'))
        foreach ($f in 'Restore-Windows.ps1', 'Start-Restore.cmd', 'restore-mint.sh', 'lib\Core.cs', 'lib\Common.ps1', 'lib\Wifi.ps1') { Copy-Item (Join-Path $PSScriptRoot $f) (Join-Path $tools $f) -Force }
    }

    # ---------------------------------------------------------------- result
    $verdict, $color, $exit = if ($Problems.Count) { 'DO NOT WIPE', 'Red', 1 } elseif ($Notes.Count) { 'READ BEFORE WIPING', 'Yellow', 2 } else { 'SAFE TO WIPE', 'Green', 0 }
    $report = @(
        "RESULT: $verdict", '', "Customer: $Customer", "PC: $env:COMPUTERNAME", "Finished: $(Get-Date -Format 'yyyy-MM-dd HH:mm')  (took $([int]((Get-Date) - $started).TotalMinutes) minutes)", "Script version: $Version", ''
        ('Files checked and identical: {0:N0} of {1:N0} ({2})' -f $check.Ok, $scan.Count, (Size $scan.Bytes))
        ('Copied again after the first try failed: {0:N0}' -f $check.Recopied), $(if ($dups.Count) { 'OneDrive files skipped because an identical one is saved: {0:N0} ({1}). See Reports\OneDrive duplicates.csv.' -f $dups.Count, (Size $dedupe.Saved) }), $(if (-not $Quick) { "Apps listed: $($apps.Count)" }), ''
        "PROBLEMS ($($Problems.Count))"; $(if ($Problems.Count) { $Problems | ForEach-Object { "  - $_" } } else { '  none' }); ''
        "READ BEFORE WIPING ($($Notes.Count))"; $(if ($Notes.Count) { $Notes | ForEach-Object { "  - $_" } } else { '  none' })
    )
    Remove-Item -LiteralPath (Join-Path $Root 'RESULT - NOT FINISHED.txt')
    $report | Set-Content -Encoding UTF8 -LiteralPath (Join-Path $Root "RESULT - $verdict.txt")

    Section 'Result'
    Say ('   {0:N0} of {1:N0} files copied and checked.' -f $check.Ok, $scan.Count) White
    foreach ($p in @($Problems) | Select-Object -First 15) { Say "   X   $p" Red }
    foreach ($n in @($Notes) | Select-Object -First 15) { Warn $n }
    if ($Problems.Count -gt 15 -or $Notes.Count -gt 15) { Say '   ...and more in the RESULT file.' }
    Write-Host ''; Write-Host "   $verdict   " -ForegroundColor Black -BackgroundColor $color
    Say "`n   The files are in $FilesDir"
    if (Test-Path -LiteralPath $OtherDir) { Say "   Everything from outside the user folder, and app data such as Firefox, is in $OtherDir" }
    Write-Host ''
}
catch {
    $exit = 1
    Write-Host ''; Write-Host "   $($_.Exception.Message)" -ForegroundColor Red
    if ($_.Exception.Message -notlike 'STOP:*') { Say $_.ScriptStackTrace }
    Write-Host '   DO NOT WIPE   ' -ForegroundColor Black -BackgroundColor Red
}
finally {
    if ($copying) { try { Show-Copies } catch { } }     # also after Ctrl+C
    if ($guard -or (Test-Path $StateFile)) { try { Stop-Protection; Say '   Sleep and Windows Update settings are back to how they were.' } catch { Warn "Some power or update settings were not restored: $($_.Exception.Message)" } }
}
if ($Unattended) { exit $exit }
