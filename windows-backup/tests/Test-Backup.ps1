# End-to-end test on a real Windows machine: builds a fake customer drive with every nasty case we
# know of, backs it up to an exFAT disk, damages things, restores, and checks. Needs admin rights.
$ErrorActionPreference = 'Stop'
$here = Split-Path $PSScriptRoot; $work = 'C:\hbtest'; $drive = "$work\drive"; $bob = "$drive\Users\bob"
$fails = 0
function Check([string]$What, [bool]$Ok) { if ($Ok) { Write-Host "PASS  $What" -ForegroundColor Green } else { Write-Host "FAIL  $What" -ForegroundColor Red; $script:fails++ } }
function Put([string]$Path, [string]$Text = 'data') { [void](New-Item -ItemType Directory -Force (Split-Path $Path)); [IO.File]::WriteAllText($Path, $Text) }
function New-TestDisk([string]$Letter, [int]$MB, [string]$FS = 'exfat') {
    "create vdisk file=`"$work\$Letter.vhd`" maximum=$MB type=expandable", "select vdisk file=`"$work\$Letter.vhd`"", 'attach vdisk', 'create partition primary', "format fs=$FS quick label=TEST$Letter", "assign letter=$Letter" |
        Set-Content "$work\dp.txt" -Encoding Ascii
    diskpart /s "$work\dp.txt" | Out-Null; if (-not (Test-Path "${Letter}:\")) { throw "test disk $Letter failed" }
}
function Run([string[]]$More) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$here\Backup.ps1" -Unattended -Everything @More | Out-Host
    $LASTEXITCODE
}

[void](New-Item -ItemType Directory -Force $work)
New-TestDisk 'V' 3000; New-TestDisk 'W' 100; New-TestDisk 'N' 3000 'ntfs'

# ---- things that must be saved
Put "$bob\Documents\letter.txt" 'hello'
Put "$bob\Documents\empty.txt" ''
$uni = "$bob\Pictures\Caf$([char]0xE9) $([char]0x65E5)$([char]0x672C) $([char]0xD83D)$([char]0xDE00).jpg"; Put $uni 'picture'
Put "$bob\Documents\hidden.txt"; (Get-Item "$bob\Documents\hidden.txt").Attributes = 'Hidden,System'
Put "$bob\Secret\in hidden.txt"; (Get-Item "$bob\Secret").Attributes = 'Directory,Hidden,System'; Put "$bob\Documents\desktop.ini"; (Get-Item "$bob\Documents\desktop.ini").Attributes = 'Hidden,System'
Put "$bob\Documents\oldoffline.txt"; attrib +o "$bob\Documents\oldoffline.txt"
$deep = "$bob\Documents"; 1..12 | ForEach-Object { $deep += '\' + ('long folder name {0:00}' -f $_) }; [void](cmd /c mkdir "\\?\$deep"); [IO.File]::WriteAllText("$work\t", 'deep'); cmd /c copy "$work\t" "\\?\$deep\deep.txt" | Out-Null
$rnd = New-Object byte[] (200MB); (New-Object Random 1).NextBytes($rnd); [IO.File]::WriteAllBytes("$bob\Videos.bin", $rnd)
1..3000 | ForEach-Object { Put "$bob\Music\lots\$($_ % 50)\$_.txt" "$_" }
Put "$bob\Private\diary.txt" 'secret'; icacls "$bob\Private" /inheritance:r /grant 'SYSTEM:(OI)(CI)F' | Out-Null
Put "$drive\OddFolder\customers.dat"
Put "$drive\Program Files\OldShop\shop.mdb"; Put "$drive\Program Files\OldShop\shop.exe"
Put "$drive\Windows.old\Users\sam\Documents\old.txt"
Put "$bob\AppData\Roaming\SomeApp\settings.ini"
Put "$bob\Documents\open.pst" 'mail'; $lock = [IO.File]::Open("$bob\Documents\open.pst", 'Open', 'ReadWrite', 'None')
Put "$bob\Documents\efs.txt" 'was encrypted'; cipher /e "$bob\Documents\efs.txt" | Out-Null
$efs = ((Get-Item "$bob\Documents\efs.txt").Attributes -band [IO.FileAttributes]::Encrypted) -ne 0; Write-Host "EFS available: $efs"
# ---- things that must not
Put "$drive\Windows\System32\x.dll"; Put "$drive\pagefile.sys"; Put "$bob\AppData\Local\Temp\junk.tmp"; Put "$bob\AppData\Local\Google\Chrome\User Data\Default\Cache\c1"
Put "$work\elsewhere\e.txt"; cmd /c mklink /j "$bob\Documents\linked" "$work\elsewhere" | Out-Null
python "$PSScriptRoot\make-dbs.py" "$bob\AppData"; if ($LASTEXITCODE) { throw 'python failed' }
# ---- OneDrive
$od = "$bob\OneDrive"; Put "$od\local.docx" 'kept on this device'; Put "$od\sub\local2.docx" 'also local'
$cloud = $true
try { Add-Type -Path "$PSScriptRoot\CloudFiles.cs"; [CloudFiles]::Register($od); [CloudFiles]::KeptLocal("$od\local.docx"); [CloudFiles]::KeptLocal("$od\sub\local2.docx"); [CloudFiles]::Folder("$od\sub"); [CloudFiles]::OnlineOnly($od, 'online.docx', 5000000) }
catch { $cloud = $false; Write-Host "Cloud Files API not usable here: $($_.Exception.Message)" }
Check 'real cloud placeholders could be created for this test' $cloud
if ($cloud) { attrib "$od\*" }

$ux = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
$before = @((powercfg /getactivescheme), (powercfg /list | Out-String), (Get-ItemProperty $ux -ErrorAction SilentlyContinue | Out-String), (Test-Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'), @(Get-CimInstance Win32_ShadowCopy).Count) -join '|'

# ---- run it
$code = Run '-Destination', 'V:\Backups', '-SourceRoot', $drive, '-Customer', 'Test: Person/1'
$root = (Get-ChildItem V:\Backups -Directory)[0].FullName; $f = "$root\Other files\C"; $b = "$root\Files"; $app = "$f\Users\bob\AppData"
Write-Host '--- result file'; $res = Get-Content "$root\RESULT - *.txt"; $res | Out-Host
Write-Host '--- first robocopy lines'; Get-Content "$root\Reports\Copy log.txt" -TotalCount 6 | Out-Host
$log = Get-Content "$root\Reports\Copy log.txt"
Write-Host '--- robocopy errors'; $log | Where-Object { $_ -match 'ERROR|0x0000|RETRY|denied|^< exit ([89]|1\d)' } | Select-Object -First 20 | Out-Host
Check 'log and live counter can read robocopy output' (@($log | Where-Object { $_ -match '^\d+\s+.*lots' }).Count -eq 3000)
Check 'verdict is READ BEFORE WIPING (exit 2)' ($code -eq 2 -and (Test-Path "$root\RESULT - READ BEFORE WIPING.txt"))
foreach ($p in 'Documents\letter.txt', 'Documents\empty.txt', 'Documents\hidden.txt', 'Documents\oldoffline.txt', 'Documents\open.pst', 'Documents\efs.txt', 'Private\diary.txt', 'OneDrive\local.docx', 'OneDrive\sub\local2.docx', 'Secret\in hidden.txt') { Check "saved: $p" ([IO.File]::Exists("$b\$p")) }
Check 'saved: app settings, outside Files' ([IO.File]::Exists("$app\Roaming\SomeApp\settings.ini") -and -not (Test-Path "$b\AppData"))
Check 'the folders are straight inside Files, without C or Users' (-not (Test-Path "$b\C") -and -not (Test-Path "$b\Users") -and @(Get-ChildItem $b -Directory).Name -contains 'Documents')
Check 'saved: unicode name' ([IO.File]::Exists($uni.Replace($bob, $b)))
Check 'saved: very long path' ((cmd /c type "\\?\$($deep.Replace($bob, $b))\deep.txt") -eq 'deep')
Check 'saved: large file' ((Get-FileHash "$b\Videos.bin").Hash -eq (Get-FileHash "$bob\Videos.bin").Hash)
Check 'saved: 3000 small files' (@(Get-ChildItem "$b\Music" -Recurse -File).Count -eq 3000)
Check 'saved: unknown folder, shop data, old Windows user' ((Test-Path "$f\OddFolder\customers.dat") -and (Test-Path "$f\Program Files\OldShop\shop.mdb") -and (Test-Path "$f\Windows.old\Users\sam\Documents\old.txt"))
Check 'open file has its contents' ([IO.File]::ReadAllText("$b\Documents\open.pst") -eq 'mail')
Check 'EFS copy is readable and not encrypted' ([IO.File]::ReadAllText("$b\Documents\efs.txt") -eq 'was encrypted' -and -not ((Get-Item "$b\Documents\efs.txt").Attributes -band [IO.FileAttributes]::Encrypted))
foreach ($p in "$f\Windows", "$f\pagefile.sys", "$f\Program Files\OldShop\shop.exe", "$b\Documents\desktop.ini", "$app\Local\Temp", "$app\Local\Google\Chrome\User Data\Default\Cache", "$b\Documents\linked", "$b\OneDrive\online.docx") { Check "left out: $($p.Replace($root, ''))" (-not (Test-Path $p)) }
if ($cloud) {
    Check 'online-only file reported' ((Get-Content "$root\Reports\Cloud-only files.csv" -Raw) -like '*online.docx*')
    Check 'online-only file was not downloaded' ((Get-Item "$od\online.docx").Attributes -band [IO.FileAttributes]::Offline)
}
Check 'link reported' (($res -join "`n") -like '*Documents\linked*')
Check 'unsaved passwords reported with the right count' (($res -join "`n") -like '*PASSWORDS NOT SAVED: bob / Chrome / Default, 2 in the browser*')
$html = [IO.File]::ReadAllText((Get-ChildItem "$root\Browsers\*Chrome*.html")[0].FullName)
Check 'Chrome bookmarks converted' ($html -match '>Caf(&#233;|\xE9) &amp; &lt;Shop&gt;<' -and ([regex]::Matches($html, '<A HREF')).Count -eq 2)
$html = [IO.File]::ReadAllText((Get-ChildItem "$root\Browsers\*Firefox*.html")[0].FullName)
Check 'Firefox bookmarks converted' (([regex]::Matches($html, 'fox\.example')).Count -eq 1 -and $html -like '*Bookmarks Toolbar*')
Check 'Firefox passwords counted as saved' ((Import-Csv "$root\Reports\Browsers.csv" | Where-Object Browser -eq Firefox).'Passwords saved' -like 'yes*')
Write-Host '--- apps'; Import-Csv "$root\Reports\Apps.csv" | Format-Table Name, Kind, 'On Linux Mint' | Out-String -Width 160 | Out-Host
Check 'apps listed' (@(Import-Csv "$root\Reports\Apps.csv").Count -gt 0)
$after = @((powercfg /getactivescheme), (powercfg /list | Out-String), (Get-ItemProperty $ux -ErrorAction SilentlyContinue | Out-String), (Test-Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'), @(Get-CimInstance Win32_ShadowCopy).Count) -join '|'
Check 'power, update and snapshot settings are back as they were' ($before -eq $after -and -not (Test-Path "$env:ProgramData\HonestBackup"))
if ($before -ne $after) { Write-Host $before; Write-Host '----'; Write-Host $after }

# ---- an NTFS drive can hold encryption and cloud markers, so make sure none reach the backup
$code = Run '-Destination', 'N:\Backups', '-SourceRoot', $drive, '-Customer', 'Ntfs'
$n = (Get-ChildItem N:\Backups -Directory)[0].FullName
$tied = @(Get-ChildItem "$n\Files", "$n\Other files" -Recurse -Force | Where-Object { $_.Attributes -band ([IO.FileAttributes]::Encrypted -bor [IO.FileAttributes]::ReparsePoint) })
$hid = @(Get-ChildItem $n -Recurse -Force | Where-Object { $_.Attributes -band [IO.FileAttributes]'Hidden, System' })
Check 'nothing in the backup is hidden, and the PC keeps its own hidden files' (-not $hid -and (Test-Path "$n\Files\Secret\in hidden.txt") -and ((Get-Item "$bob\Documents\hidden.txt" -Force).Attributes -band [IO.FileAttributes]::Hidden)); $hid | Select-Object -First 5 | ForEach-Object { Write-Host $_.FullName $_.Attributes }
Check 'NTFS backup holds only plain files' ($code -eq 2 -and -not $tied -and [IO.File]::ReadAllText("$n\Files\OneDrive\local.docx") -eq 'kept on this device')
Write-Host ((Get-Content "$n\RESULT - *.txt") -like 'Copied again*'); $tied | ForEach-Object { Write-Host $_.FullName $_.Attributes }

# ---- robocopy alone should have done nearly all the work
$again = [int](($res | Where-Object { $_ -like 'Copied again*' }) -replace '\D', '')
# The two that are left to the second pass on purpose: the EFS file and the one with an old offline flag.
Check "robocopy copied everything else, synced OneDrive files included (second pass: $again)" ($again -eq 2)
Check 'robocopy hit no errors' (-not ($log | Where-Object { $_ -match '^< exit ([89]|1\d)' }))

# ---- verifier must notice damage, repair it, and refuse when it cannot
. "$here\lib\Common.ps1"; . "$here\lib\Protect.ps1"; Import-Core
function New-Entry($s, $rel) { $e = New-Object HonestBackup.Entry; $e.Src = $s; $e.Rel = "C\$rel"; $e }
$s = New-Object HonestBackup.Source; $s.Name = 'C'; $s.Live = "$drive\"; $s.AddHome('Users\bob', 'Files')
[IO.File]::WriteAllText("$b\Documents\letter.txt", 'hellO'); Remove-Item "$f\OddFolder\customers.dat"
$v = New-Object HonestBackup.Verifier; $v.DestFiles = $root; $v.Files = New-Object 'Collections.Generic.List[HonestBackup.Entry]'
foreach ($r in 'Users\bob\Documents\letter.txt', 'OddFolder\customers.dat', 'Users\bob\Documents\open.pst', 'Users\bob\nope.txt', 'Users\bob\Documents\empty.txt') { $v.Files.Add((New-Entry $s $r)) }
Watch-Worker $v 0 { 0 } { 'verify' }
Check 'damaged and missing copies are detected and repaired' ($v.Recopied -eq 2 -and [IO.File]::ReadAllText("$b\Documents\letter.txt") -ceq 'hello' -and (Test-Path "$f\OddFolder\customers.dat"))
Check 'unreadable original is reported as a problem' ($v.Bad -eq 1 -and $v.Files[2].Error)
Check 'deleted original is reported' ($v.Vanished -eq 1)

# ---- Wi-Fi. Test machines have no Wi-Fi, so netsh is replaced by a stand-in that exports and records profiles.
. "$here\lib\Wifi.ps1"
function New-WifiXml([string]$Name, [string]$Auth, [string]$Extra, [string]$Mode = 'auto') {
    $hex = -join ([Text.Encoding]::UTF8.GetBytes($Name) | ForEach-Object { $_.ToString('X2') })
    "<?xml version=`"1.0`"?><WLANProfile xmlns=`"http://www.microsoft.com/networking/WLAN/profile/v1`"><name>$([Security.SecurityElement]::Escape($Name))</name><SSIDConfig><SSID><hex>$hex</hex><name>$([Security.SecurityElement]::Escape($Name))</name></SSID></SSIDConfig><connectionType>ESS</connectionType><connectionMode>$Mode</connectionMode><MSM><security><authEncryption><authentication>$Auth</authentication><encryption>$(if ($Auth -eq 'open') { 'none' } else { 'AES' })</encryption><useOneX>$(if ($Auth -eq 'WPA2') { 'true' } else { 'false' })</useOneX></authEncryption>$Extra</security></MSM></WLANProfile>"
}
$key = '<sharedKey><keyType>passPhrase</keyType><protected>{0}</protected><keyMaterial>pass &amp; word 1</keyMaterial></sharedKey>'
$script:nets = [ordered]@{ 'Wi-Fi-Home & Garden' = (New-WifiXml 'Home & Garden' 'WPA2PSK' ($key -f 'false')); 'Wi-Fi-Cafe' = (New-WifiXml 'Cafe' 'open' '' 'manual')
    'Wi-Fi-Office' = (New-WifiXml 'Office' 'WPA2' ''); 'Wi-Fi-Locked' = (New-WifiXml 'Locked' 'WPA2PSK' ($key -f 'true')); 'Wi-Fi 2-Home & Garden' = (New-WifiXml 'Home & Garden' 'WPA2PSK' ($key -f 'false')) }
$script:added = @()
function netsh {
    if ($args[1] -eq 'export') { $d = $args[3] -replace '^folder='; foreach ($k in $nets.Keys) { [IO.File]::WriteAllText("$d\$k.xml", $nets[$k]) }; $global:LASTEXITCODE = 0 }
    elseif ($args[4] -eq 'user=all' -and $args[3] -like '*Cafe*') { $global:LASTEXITCODE = 1 }
    else { $script:added += ($args[3..4] -join ' '); $global:LASTEXITCODE = 0 }
}
Put "$work\store\{x}\1.xml" (New-WifiXml 'Forgotten' 'WPA2PSK' ($key -f 'true'))
$w = Export-Wifi "$root\Wi-Fi" "$work\store"
Check 'Wi-Fi: only networks that can reconnect are kept' (($w.Saved -join ',') -eq 'Home & Garden,Cafe' -and @(Get-ChildItem "$root\Wi-Fi").Count -eq 2)
Check 'Wi-Fi: every other network is named' ($w.Missed.Count -eq 3 -and ($w.Missed -join '|') -like '*Office: work*Locked: *Forgotten: the export failed*')
$w = Import-Wifi "$root\Wi-Fi"
Check 'Wi-Fi: restore adds them, for one user when all users is refused' ($w.Added.Count -eq 2 -and -not $w.Failed -and $added.Count -eq 2 -and ($added -join '|') -like '*Cafe.xml user=current*' -and ($added -join '|') -like '*Garden.xml user=all*')
$script:nets = [ordered]@{}; [void](New-Item -ItemType Directory -Force "$work\store2\{x}"); Set-Content "$work\store2\{x}\1.xml" '<?xml version="1.0"?><Other/>'
$w = Export-Wifi "$work\wifi2" "$work\store2"
Check 'Wi-Fi: a record without a name is not called a failed network' (-not $w.Saved -and -not $w.Missed -and $w.Unsure -like '*Manage known networks*')
$w = Export-Wifi "$work\wifi2" "$work\nothing"
Check 'Wi-Fi: a PC without networks reports nothing' (-not $w.Saved -and -not $w.Missed -and -not $w.Unsure)
Remove-Item function:netsh
Copy-Item "$root\Wi-Fi" "$work\wifi-keep" -Recurse

# ---- crash cleanup: protection left on by a killed run is undone by the next one
[void](Start-Protection); [HonestBackup.KeepAwake]::Stop()
Check 'protection switches plan and pauses updates' ((powercfg /getactivescheme) -like '*Honest Backup*' -and (Get-ItemProperty $ux).PauseUpdatesExpiryTime)

# ---- resume
Get-ChildItem "$root\RESULT*" | Remove-Item; Set-Content "$root\RESULT - NOT FINISHED.txt" 'x'; Remove-Item "$b\Videos.bin"
$code = Run '-Destination', 'V:\Backups', '-SourceRoot', $drive, '-Customer', 'Test'
Check 'interrupted backup resumes in the same folder' ($code -eq 2 -and @(Get-ChildItem V:\Backups -Directory).Count -eq 1 -and (Test-Path "$b\Videos.bin"))
Check 'left-over settings were cleaned up' ((powercfg /getactivescheme) -notlike '*Honest Backup*' -and -not (Test-Path "$env:ProgramData\HonestBackup"))

# ---- worst half-copied file: right size and date, so robocopy skips it, but the end was never written
$v1 = "$b\Videos.bin"; $when = (Get-Item $v1).LastWriteTimeUtc
$fs = [IO.File]::OpenWrite($v1); $fs.Position = 150MB; $zero = New-Object byte[] (50MB); $fs.Write($zero, 0, $zero.Length); $fs.Close(); (Get-Item $v1).LastWriteTimeUtc = $when
Get-ChildItem "$root\RESULT*" | Remove-Item; Set-Content "$root\RESULT - NOT FINISHED.txt" 'x'
$code = Run '-Destination', 'V:\Backups', '-SourceRoot', $drive, '-Customer', 'Test'
Check 'half-copied file that looks complete is caught and replaced' ($code -eq 2 -and (Get-FileHash $v1).Hash -eq (Get-FileHash "$bob\Videos.bin").Hash)

# ---- kill the whole program in the middle of copying, as closing the window or Task Manager would
Remove-Item N:\Backups -Recurse -Force
$p = Start-Process powershell.exe -PassThru -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$here\Backup.ps1`" -Unattended -Everything -Destination N:\Backups -SourceRoot $drive -Customer Killed"
$t0 = Get-Date; while (-not (Get-Process robocopy -ErrorAction SilentlyContinue) -and ((Get-Date) - $t0).TotalSeconds -lt 180) { Start-Sleep -Milliseconds 20 }
$seen = [bool](Get-Process robocopy -ErrorAction SilentlyContinue); $p.Kill(); $p.WaitForExit(); Start-Sleep 2
$k = (Get-ChildItem N:\Backups -Directory)[0].FullName
Check 'killed run: copying had started, and robocopy stopped with it' ($seen -and -not (Get-Process robocopy -ErrorAction SilentlyContinue))
Check 'killed run: folder is marked not finished' ((Test-Path "$k\RESULT - NOT FINISHED.txt") -and @(Get-ChildItem "$k\RESULT*").Count -eq 1)
$code = Run '-Destination', 'N:\Backups', '-SourceRoot', $drive, '-Customer', 'Killed'
Check 'killed run: next run finishes it in the same folder and cleans up' ($code -eq 2 -and @(Get-ChildItem N:\Backups -Directory).Count -eq 1 -and -not (Test-Path "$k\RESULT - NOT FINISHED.txt") -and (powercfg /getactivescheme) -notlike '*Honest Backup*' -and -not (Test-Path "$env:ProgramData\HonestBackup"))

# ---- Ctrl+C: the worker is told to stop and robocopy goes with it
$s2 = New-Object HonestBackup.Source; $s2.Name = 'C'; $s2.Live = "$drive\"; $s2.RoboRoot = "$drive\"
$c = New-Object HonestBackup.Copier; $c.Jobs = New-Object 'Collections.Generic.List[HonestBackup.Job]'; $c.DestFiles = "$work\cancel"; $c.LogPath = "$work\cancel.log"; [void](New-Item -ItemType Directory $c.DestFiles)
1..200 | ForEach-Object { $j = New-Object HonestBackup.Job; $j.Src = $s2; $j.Rel = 'Users\bob\Music'; $j.Recurse = $true; $c.Jobs.Add($j) }
$c.Start(); while (-not (Get-Process robocopy -ErrorAction SilentlyContinue)) { Start-Sleep -Milliseconds 20 }; $c.Cancel(); Start-Sleep 1
Check 'cancel stops the copy at once' (-not $c.Running -and $c.JobsDone -lt 200 -and -not (Get-Process robocopy -ErrorAction SilentlyContinue))

# ---- the whole real C: drive onto a disk that is far too small: scans everything, copies nothing
$code = Run '-Destination', 'W:\Backups', '-Customer', 'Small'
Check 'too little space stops before copying' ($code -eq 1 -and -not (Test-Path W:\Backups))

# ---- from the top of a real drive, which is hidden + system: File Explorer must still show what was copied
New-TestDisk 'R' 500 'ntfs'; Put 'R:\Users\zoe\NTUSER.DAT'; Put 'R:\Users\zoe\Documents\z.txt' 'zoe'; [IO.File]::WriteAllText('R:\loose.txt', 'data')
robocopy R:\ N:\probe /E /B /COPY:DAT /DCOPY:T /XJ /R:1 /W:1 | Out-Null
$raw = (Get-Item N:\probe -Force).Attributes; Write-Host "R:\ is $((Get-Item R:\ -Force).Attributes); what robocopy alone makes of it: $raw"
Check 'robocopy alone hides the copied drive folder (the reason for this test)' ([bool]($raw -band [IO.FileAttributes]::Hidden))
foreach ($mode in '-Quick', '-Everything') {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$here\Backup.ps1" -Unattended $mode -Destination "N:\Top$mode" -SourceRoot R:\ -Customer Zoe | Out-Host
    $fd = (Get-ChildItem "N:\Top$mode" -Directory)[0].FullName
    # no -Force here: hidden folders stay out of this list, as they do in File Explorer
    Check "copied folders are visible ($mode)" (@(Get-ChildItem $fd).Name -contains 'Files' -and (@(Get-ChildItem "$fd\Files").Name -join '|') -eq 'Documents' -and [IO.File]::ReadAllText("$fd\Files\Documents\z.txt") -eq 'zoe')
    if ($mode -eq '-Everything') { Check 'files from the top of the drive are visible too' (@(Get-ChildItem "$fd\Other files").Name -eq 'C' -and @(Get-ChildItem "$fd\Other files\C").Name -contains 'loose.txt') }
}

# ---- the drive list: measured first, and a drive that cannot hold the backup cannot be picked
New-TestDisk 'X' 6000 'fat32'; New-TestDisk 'S' 1500
$big = "$work\big"; Put "$big\Users\ann\Videos\note.txt"
$fs = [IO.File]::Create("$big\Users\ann\Videos\film.mp4"); fsutil sparse setflag "$big\Users\ann\Videos\film.mp4" | Out-Null; $fs.SetLength(4GB); $fs.Close()
@('q', '', 'q', '', 'q', '', 'q') | Set-Content "$work\q.txt" -Encoding Ascii
cmd /c "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$here\Backup.ps1`" -SourceRoot $big < $work\q.txt > $work\q.out 2>&1"
$q = Get-Content "$work\q.out"; $q | Out-Host; $all = $q -join "`n"
Check 'data is measured before the drive list' ($all.IndexOf('files to save') -gt 0 -and $all.IndexOf('files to save') -lt $all.IndexOf('== Where to save it'))
Check 'too small drive is refused with the shortfall' ([bool]($q -match '^   -  S: .*too small.* short'))
Check 'FAT32 drive is refused for a 4 GB file' ([bool]($q -match '^   -  X: .*FAT32, which cannot hold'))
Check 'quitting there copies nothing' ($all -like '*Nothing was copied*' -and -not (Test-Path S:\Backups) -and -not (Test-Path X:\Backups))
$code = Run '-Destination', 'X:\Backups', '-SourceRoot', $big
Check 'FAT32 given by hand is refused too' ($code -eq 1 -and -not (Test-Path X:\Backups))

# ---- by default only the main folders are saved, and everything else is shown with its size
$c = "$work\cust"; $a = "$c\Users\ann"; $hb = "$a\AppData\Roaming\Mozilla\Firefox\Profiles\p"
function Big([string]$Path, [int]$KB) { Put $Path ('x' * ($KB * 1024)) }
Put "$a\NTUSER.DAT"; Put "$c\Users\ben\NTUSER.DAT"; Put "$c\Users\ben\Documents\ben.txt"; Put "$c\Users\erik\Documents\erik.txt"; Put "$c\Users\Public\Documents\pub.txt"
foreach ($m in 'Desktop', 'Documents', 'Downloads', 'OneDrive - Work') { Put "$a\$m\sub\$m.txt" $m }
Put "$a\Pictures\a\b\cat.JPG"; Put "$a\Pictures\list.txt"; Put "$a\Music\sub\lyrics.txt"; Put "$a\Videos\desktop.ini"; Put "$a\OneDrive - Work\Videos\clip.mp4"; [void](New-Item -ItemType Directory "$a\Pictures\Camera Roll", "$a\OneDrive - Work\Music")
foreach ($p in 'Documents\same.txt', 'OneDrive - Work\Documents\same.txt', 'OneDrive - Work\Documents\deep\same.txt') { Put "$a\$p" 'identical' }
Put "$a\Documents\newer.txt" 'version 1'; Put "$a\OneDrive - Work\Documents\newer.txt" 'version 2'; Put "$a\OneDrive - Work\Documents\renamed.txt" 'identical'; Put "$a\OneDrive - Work\Documents\deep\er\only.txt" 'only here'; Put "$a\OneDrive - Work\Documents\clean\x\y.txt" 'y'
Put "$a\loose.txt"; Put "$a\AppData\Local\BraveSoftware\Brave-Browser\User Data\Default\Bookmarks" '{"roots":{"bookmark_bar":{"children":[{"type":"url","name":"x","url":"https://x.example"}]}}}'; Put "$hb\places.sqlite" 'fox'
Big "$c\Terry\Downloads\t.txt" 900; Big "$a\Games\g.dat" 500; Big "$a\AppData\Roaming\App\s.ini" 400; Big "$a\AppData\Local\Microsoft\Outlook\mail.pst" 10
Big "$c\ProgramData\Apple\AMP\a.bin" 300; Put "$c\Program Files (x86)\Steam\appcache\x.jpg"; Put "$c\Program Files (x86)\Steam\userdata\1\save.dat"; Put "$c\Program Files\Shop\shop.mdb"
function Pick-Run([string[]]$Answers, [string]$Folder) {
    @($Answers) + @('') * 5 | Set-Content "$work\q.txt" -Encoding Ascii; Remove-Item $Folder -Recurse -Force -ErrorAction SilentlyContinue
    cmd /c "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$here\Backup.ps1`" -SourceRoot $c -Destination $Folder -Customer Ann < $work\q.txt > $work\q.out 2>&1"
    Get-Content "$work\q.out" | Out-Host
    (Get-ChildItem $Folder -Directory)[0].FullName
}
function Tree([string]$Root) { @(Get-ChildItem "$Root\Files", "$Root\Other files" -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($Root.Length + 1) } | Sort-Object) -join '|' }
# whose files: the list is sorted by last use, so look ann up instead of assuming a number
(Get-Item "$a\NTUSER.DAT").LastWriteTime = Get-Date; (Get-Item "$c\Users\ben\NTUSER.DAT").LastWriteTime = (Get-Date).AddDays(-900)
$t1 = Pick-Run @('7', '1', '') 'N:\Pick1'; $q = Get-Content "$work\q.out"; $all = $q -join "`n"; $got = Tree $t1; Write-Host $got
$want = @(foreach ($m in 'Desktop', 'Documents', 'Downloads', 'OneDrive - Work') { "Files\$m\sub\$m.txt" }) + 'Files\Pictures\a\b\cat.JPG', 'Files\Pictures\list.txt', 'Files\OneDrive - Work\Videos\clip.mp4', 'Files\Documents\same.txt', 'Files\Documents\newer.txt', 'Files\OneDrive - Work\Documents\newer.txt', 'Files\OneDrive - Work\Documents\renamed.txt', 'Files\OneDrive - Work\Documents\deep\er\only.txt', 'Files\OneDrive - Work\Documents\clean\x\y.txt', 'Files\loose.txt', 'Other files\C\Users\ann\AppData\Roaming\Mozilla\Firefox\Profiles\p\places.sqlite', 'Other files\C\Users\Public\Documents\pub.txt'
Check 'only the main folders and Firefox are saved' ($got -eq (($want | Sort-Object) -join '|'))
Check 'one person can be chosen, and a wrong number asks again' ($all -like '*1) ann*2) ben*' -and $all -like '*Please type numbers from 1 to 2*')
foreach ($p in 'Terry', 'Users\ann\Games', 'Users\ann\AppData', 'Users\ben', 'Users\erik', 'ProgramData\Apple', 'Program Files (x86)\Steam', 'Program Files\Shop') { Check "shown as left out: $p" ([bool]($q -match ('^\s+\d+\) .*' + [regex]::Escape("$c\$p") + '(\s|$)'))) }
Check 'old email on this PC is shown first' ([bool]($q -match '^\s+1\) .*Outlook email'))
Check 'a missing password list is unknown, not 0' ($all -like '*ann / Brave / Default: 1 bookmarks, unknown passwords*' -and $all -like '*PASSWORDS NOT SAVED: ann / Brave*')
Check 'a folder with no account is called that' ([bool]($q -match 'Users\\erik  no account') -and [bool]($q -match 'Users\\ben  another person'))
$r1 = Get-Content "$t1\RESULT*.txt" -Raw
$dl = @(Import-Csv "$t1\Reports\OneDrive duplicates.csv")
Check 'identical OneDrive files are saved once and listed, different ones are both kept' ($dl.Count -eq 2 -and $dl[0].'Identical copy in this backup' -eq 'Files\Documents\same.txt' -and $r1 -like '*identical one is saved: 2 *' -and [IO.File]::ReadAllText("$t1\Files\Documents\newer.txt") -eq 'version 1' -and [IO.File]::ReadAllText("$t1\Files\OneDrive - Work\Documents\newer.txt") -eq 'version 2')
$z = New-Object HonestBackup.Scanner; $zs = New-Object HonestBackup.Source; $zs.Name = 'C'; $zs.Live = "$c\"; $zs.RoboRoot = "$c\"; $zs.System = $true; $z.Sources.Add($zs); $z.Start(); while ($z.Running) { Start-Sleep -Milliseconds 50 }
$zd = New-Object HonestBackup.Deduper; $zd.Scan = $z; $zd.Homes = [string[]]'Users\ann'; $zd.Real = [string[]]'Users\ann\OneDrive - Work\Documents'; $zd.Start(); while ($zd.Running) { Start-Sleep -Milliseconds 50 }
Check 'a Documents folder that Windows moved into OneDrive is saved in full' ($z.Count -gt 10 -and $zd.Found.Count -eq 0)
Check 'media folders without media are left out' (-not (Test-Path "$t1\Files\Music") -and -not (Test-Path "$t1\Files\Videos") -and -not (Test-Path "$t1\Files\OneDrive - Work\Music"))
Check 'other files in such a folder are named, an empty one is not' ($r1 -like '*Users\ann\Music has no pictures, music or videos in it, but it does have 1 other file*lyrics.txt*' -and $r1 -notlike '*ann\Videos*' -and [bool]($q -match '^\s+\d+\) .*ann\\Music  no pictures'))
$csv = Import-Csv "$t1\Reports\Left out on purpose.csv"
Check 'result and report name what was left out' ($r1 -like '*LEFT OUT, and gone after a wipe:*Terry*' -and [long]($csv | Where-Object Path -eq "$c\Terry").Size -eq 900KB)
$n = [regex]::Match($all, '(?m)^\s+(\d+)\) .*\\Terry(\s|$)').Groups[1].Value
$t2 = Pick-Run @('1', '99', "$n") 'N:\Pick2'; $got2 = Tree $t2
Check 'one left out folder can be added by number' ($got2 -eq ((@($want) + 'Other files\C\Terry\Downloads\t.txt' | Sort-Object) -join '|') -and (Get-Content "$work\q.out" -Raw) -like '*Not understood: 99*')
Remove-Item N:\Pick1, N:\Pick2 -Recurse -Force

# ---- Windows moved Desktop and Documents into OneDrive (a made-up account, with its own registry file)
$m = "$work\moved"; $u = "$m\Users\kay"; $sid = 'S-1-5-21-11-22-33-4444'; $pl = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$sid"
Put "$u\NTUSER.DAT"; Put "$u\OneDrive\Desktop\a.txt" 'new'; Put "$u\Desktop\a.txt" 'old'; Put "$u\OneDrive\Documents\b.txt" 'same'; Put "$u\Downloads\b.txt" 'same'; Put "$u\OneDrive\other\b.txt" 'same'
[void](New-Item -ItemType Directory "$u\Documents"); Put "$u\OneDrive\Pictures\p.png"; Put "$m\Data\Tunes\t.mp3"
[void](New-Item 'HKCU:\HbTest' -Force); reg save HKCU\HbTest "$work\kay.hiv" /y | Out-Null; reg load "HKU\$sid" "$work\kay.hiv" | Out-Null; [void](New-Item $pl -Force); Set-ItemProperty $pl ProfileImagePath $u
$uf = "HKU\$sid\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"
foreach ($x in @('Desktop', '%USERPROFILE%\OneDrive\Desktop'), @('Personal', "$u\OneDrive\Documents"), @('My Pictures', '%USERPROFILE%\OneDrive\Pictures'), @('My Music', "$m\Data\Tunes"), @('My Video', '%USERPROFILE%\Videos')) { reg add $uf /v $x[0] /t REG_EXPAND_SZ /d $x[1] /f | Out-Null }
foreach ($mode in '-Quick', '-Everything') {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$here\Backup.ps1" -Unattended $mode -SourceRoot $m -Destination "N:\Moved$mode" -Customer Kay | Out-Host
    $kb = (Get-ChildItem "N:\Moved$mode" -Directory)[0].FullName; $got = Tree $kb; Write-Host $got
    Check "folders moved into OneDrive are straight in Files, and an old one is kept beside it ($mode)" ($got -eq ((@('Files\Desktop\a.txt', 'Files\Desktop (old, not in use)\a.txt', 'Files\Documents\b.txt', 'Files\Downloads\b.txt', 'Files\Pictures\p.png', 'Files\Music\t.mp3') | Sort-Object) -join '|') -and [IO.File]::ReadAllText("$kb\Files\Desktop\a.txt") -eq 'new' -and [IO.File]::ReadAllText("$kb\Files\Desktop (old, not in use)\a.txt") -eq 'old' -and -not (Test-Path "$kb\Files\Documents (old, not in use)"))
}
[gc]::Collect(); reg unload "HKU\$sid" | Out-Null; Remove-Item $pl, 'HKCU:\HbTest' -Recurse

# ---- quick copy
Put "$c\Users\ann\Documents\old flag.txt" 'flag'; attrib +o "$c\Users\ann\Documents\old flag.txt"
@('1') + @('') * 5 | Set-Content "$work\q.txt" -Encoding Ascii
cmd /c "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$here\Backup.ps1`" -Quick -SourceRoot $c -Destination N:\Quick -Customer Ann < $work\q.txt > $work\q.out 2>&1"
$q = Get-Content "$work\q.out"; $q | Out-Host; $k = (Get-ChildItem N:\Quick -Directory)[0].FullName; $all = $q -join "`n"
$wantQ = @($want | Where-Object { $_ -notlike '*AppData*' }) + 'Files\Documents\old flag.txt'
Check 'quick copy: exactly the main folders, no browser data' ((Tree $k) -eq (($wantQ | Sort-Object) -join '|'))
Check 'quick copy: nothing else is made' (-not (Test-Path "$k\Browsers") -and -not (Test-Path "$k\Wi-Fi") -and -not (Test-Path "$k\Restore tools") -and -not (Test-Path "$k\Reports\Apps.csv") -and $all -notlike '*LEFT OUT unless*')
Check 'quick copy: every file is compared, and it never says safe to wipe' ((Test-Path "$k\RESULT - READ BEFORE WIPING.txt") -and @(Get-Content "$k\SHA256SUMS.txt").Count -eq $wantQ.Count -and $all -like '*Only the main folders were copied*' -and $all -like '*ann\Music has no pictures*' -and $all -notlike '*SAFE TO WIPE*')
$dam = "$k\Files\Documents\sub\Documents.txt"; $when = (Get-Item $dam).LastWriteTimeUtc; [IO.File]::WriteAllText($dam, 'DocumentX'); (Get-Item $dam).LastWriteTimeUtc = $when
Get-ChildItem "$k\RESULT*" | Remove-Item; Set-Content "$k\RESULT - NOT FINISHED.txt" 'x'; Remove-Item "$k\Files\Pictures" -Recurse -Force
$code = Run '-Destination', 'N:\Quick', '-SourceRoot', $c, '-Customer', 'Full'
Check 'a full backup never continues a quick copy' ($code -eq 2 -and @(Get-ChildItem N:\Quick -Directory).Count -eq 2 -and (Test-Path "$k\RESULT - NOT FINISHED.txt"))
$full = @(Get-ChildItem N:\Quick -Directory | Where-Object Name -like 'Full*')[0].FullName
Check 'several people each get their own folder' ((@(Get-ChildItem "$full\Files").Name -join '|') -eq 'ann|ben|erik' -and (Test-Path "$full\Files\ben\Documents\ben.txt") -and (Test-Path "$full\Files\ann\Music\sub\lyrics.txt") -and -not (Test-Path "$full\Files\ann\AppData"))
$t = "$work\annsnew"; & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$full\Restore tools\Restore-Windows.ps1" -Unattended -User ann -TargetProfile $t | Out-Host
Check 'restore picks the right person out of several' ($LASTEXITCODE -eq 0 -and (Test-Path "$t\Desktop\OLD FILES\Documents\sub\Documents.txt") -and -not (Test-Path "$t\Desktop\OLD FILES\Documents\ben.txt") -and -not (Test-Path "$t\Desktop\OLD FILES\ann"))
# with everyone instead of only ann, the folders would mix, so the unfinished copy is left alone
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$here\Backup.ps1" -Unattended -Quick -SourceRoot $c -Destination N:\Quick -Customer Two | Out-Host
Check 'an unfinished copy of other people is not continued' ((Test-Path "$k\RESULT - NOT FINISHED.txt") -and @(Get-ChildItem N:\Quick -Directory).Count -eq 3)
@('1') + @('') * 5 | Set-Content "$work\q.txt" -Encoding Ascii
cmd /c "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$here\Backup.ps1`" -Quick -SourceRoot $c -Destination N:\Quick < $work\q.txt > $work\q.out 2>&1"
Check 'quick copy: continues its own unfinished copy and repairs a damaged file' ([IO.File]::ReadAllText($dam) -ceq 'Documents' -and (Tree $k) -eq (($wantQ | Sort-Object) -join '|') -and (Test-Path "$k\RESULT - READ BEFORE WIPING.txt"))
Remove-Item N:\Quick -Recurse -Force

# ---- picking a drive from the list
@('1', '', '99', '', '1', 'Ann') + @('') * 5 | Set-Content "$work\q.txt" -Encoding Ascii
cmd /c "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$here\Backup.ps1`" -SourceRoot $c < $work\q.txt > $work\q.out 2>&1"
Get-Content "$work\q.out" | Out-Host
$done = @(Get-Volume | Where-Object DriveLetter | ForEach-Object { Get-ChildItem "$($_.DriveLetter):\Backups\Ann_*\Files\loose.txt" -ErrorAction SilentlyContinue })
Check 'picking from the list works, and a wrong number just asks again' ($done.Count -eq 1)

# ---- restore to Windows
$lock.Close(); $t = "$work\newuser"; $o = "$t\Desktop\OLD FILES"
function Restore([string[]]$More) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$root\Restore tools\Restore-Windows.ps1" -Unattended -User bob -TargetProfile $t @More | Out-Host; $LASTEXITCODE }
$code = Restore
Check 'restore puts everything in OLD FILES on the desktop' ($code -eq 0 -and @(Get-ChildItem $t).Count -eq 1 -and (Test-Path "$o\OneDrive\local.docx") -and (Test-Path "$o\Pictures") -and (Test-Path "$o\Videos.bin") -and -not (Test-Path "$o\AppData") -and -not (Test-Path "$o\RESTORE NOT FINISHED.txt"))
Put "$o\Documents\letter.txt" 'edited by the customer'
$code = Restore
Check 'restoring again never overwrites, and says so' ($code -eq 1 -and [IO.File]::ReadAllText("$o\Documents\letter.txt") -like 'edited*' -and @(Get-Content "$o\Restore problems.txt").Count -eq 1)
Put "$o\Documents\letter.txt" 'he'; Put "$o\RESTORE NOT FINISHED.txt"
$code = Restore
Check 'half-copied file from a cut-off restore is replaced' ($code -eq 0 -and [IO.File]::ReadAllText("$o\Documents\letter.txt") -eq 'hello')
$t = "$work\newuser2"
$code = Restore '-Desktop', "$t\OneDrive\Desktop"
Check 'desktop synced by OneDrive gets only a shortcut' ($code -eq 0 -and (Test-Path "$t\OLD FILES\Documents\letter.txt") -and @(Get-ChildItem "$t\OneDrive" -Recurse -File).Count -eq 1 -and (Test-Path "$t\OneDrive\Desktop\OLD FILES.lnk"))

# ---- a backup made before Files held the folders directly still restores
$ob = "$work\oldbackup"; Put "$ob\Files\C\Users\bob\Documents\letter.txt" 'hello'; Put "$ob\Files\C\Users\Public\p.txt"; Put "$ob\Files\C\Terry\t.txt"; Put "$ob\Files\C\Users\bob\AppData\x.ini"
(Get-Item "$ob\Files\C").Attributes = 'Directory,Hidden,System'
[IO.File]::WriteAllText("$ob\SHA256SUMS.txt", "$((Get-FileHash "$ob\Files\C\Users\bob\Documents\letter.txt").Hash.ToLower()) *Files/C/Users/bob/Documents/letter.txt`n")
$t = "$work\newuser3"; $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$root\Restore tools\Restore-Windows.ps1" -Backup $ob -Unattended -User bob -TargetProfile $t; $code = $LASTEXITCODE; $out | Out-Host
Check 'older backup layout still restores' ($code -eq 0 -and (Test-Path "$t\Desktop\OLD FILES\Documents\letter.txt") -and -not (Test-Path "$t\Desktop\OLD FILES\AppData") -and ($out -join "`n") -like '*All 1 restored files match*C\Terry*')

# hand the backup to the Linux job, with the Wi-Fi files the later runs replaced
[void](New-Item -ItemType Directory -Force "$root\Wi-Fi"); Copy-Item "$work\wifi-keep\*" "$root\Wi-Fi" -Force
7z a -mx1 -bso0 -bsp0 "$env:GITHUB_WORKSPACE\backup.7z" $root; Check 'backup packed for the Linux test' ($LASTEXITCODE -eq 0)
if ($cloud) { [CloudFiles]::Unregister($od) }
Write-Host "`n$fails failed"; exit [int]($fails -gt 0)
