# Rehearsal, part 1: a made-up customer's PC is backed up onto a "USB", with everything going wrong on the way.
# Runs on a throwaway Windows machine. The whole real C: drive is backed up, not a sample folder.
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot; $kit = Split-Path (Split-Path $here); $work = 'C:\Windows\Temp\sim'; $fails = 0   # inside Windows, so not part of the backup
function Check([string]$What, [bool]$Ok) { if ($Ok) { Write-Host "PASS  $What" -ForegroundColor Green } else { Write-Host "FAIL  $What" -ForegroundColor Red; $script:fails++ } }
function Py { $ErrorActionPreference = 'Continue'; python @args 2>&1 | ForEach-Object { "$_" } | Out-Host; $LASTEXITCODE }
[void](New-Item -ItemType Directory -Force $work, "$work\developer junk")
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Con {
  [DllImport("kernel32")] public static extern bool FreeConsole();
  [DllImport("kernel32")] public static extern bool AttachConsole(int pid);
  [DllImport("kernel32")] public static extern bool SetConsoleCtrlHandler(IntPtr h, bool add);
  [DllImport("kernel32")] public static extern bool GenerateConsoleCtrlEvent(int e, int group);
}
'@
[void][Con]::SetConsoleCtrlHandler([IntPtr]::Zero, $false)   # let programs started from here receive Ctrl+C

Write-Host '=== the customer'
pip install --quiet selenium 2>&1 | Out-Null
foreach ($u in 'margaret', 'dave') {
    $pw = ConvertTo-SecureString 'Sim-Pass-2026!' -AsPlainText -Force
    [void](New-LocalUser $u -Password $pw); Add-LocalGroupMember -SID S-1-5-32-545 -Member $u -ErrorAction SilentlyContinue
    Start-Process cmd.exe '/c exit' -Credential (New-Object Management.Automation.PSCredential $u, $pw) -LoadUserProfile -WorkingDirectory C:\Windows -Wait   # Windows creates the profile
}
$m = 'C:\Users\margaret'; $d = 'C:\Users\dave'
Check 'Windows made real profiles for two users' ((Test-Path "$m\NTUSER.DAT") -and (Test-Path "$d\NTUSER.DAT"))
Check 'made-up files created' ((Py "$here\files.py" make $m 1 "$work\margaret.json" big) -eq 0 -and (Py "$here\files.py" make $d 2 "$work\dave.json") -eq 0)
[void](New-Item -ItemType Directory "$m\OneDrive"); [IO.File]::WriteAllText("$m\OneDrive\kept here.docx", 'on this PC')
Add-Type -Path "$here\..\CloudFiles.cs"; [CloudFiles]::Register("$m\OneDrive"); [CloudFiles]::KeptLocal("$m\OneDrive\kept here.docx"); 1..25 | ForEach-Object { [CloudFiles]::OnlineOnly("$m\OneDrive", "cloud photo $_.jpg", 3000000) }
$pst = [IO.File]::Open("$m\Documents\Outlook.pst", 'Create', 'ReadWrite', 'None'); $b = New-Object byte[] 5000000; (New-Object Random 5).NextBytes($b); $pst.Write($b, 0, $b.Length); $pst.Flush()

Write-Host '=== real browsers'
$chrome = (Py "$here\browsers.py" seed-chromium chrome "$work\chrome") -eq 0
$edge = (Py "$here\browsers.py" seed-chromium edge "$work\edge") -eq 0
$fox = (Py "$here\browsers.py" seed-firefox "$work\fox") -eq 0
Check 'Chrome, Edge and Firefox ran' ($chrome -and $edge -and $fox)
[void](New-Item -ItemType Directory -Force "$m\AppData\Local\Google\Chrome", "$m\AppData\Local\Microsoft\Edge", "$m\AppData\Roaming\Mozilla\Firefox\Profiles")
if (Test-Path "$m\AppData\Local\Microsoft\Edge\User Data") { Remove-Item "$m\AppData\Local\Microsoft\Edge\User Data" -Recurse -Force }
Move-Item "$work\chrome" "$m\AppData\Local\Google\Chrome\User Data"; Move-Item "$work\edge" "$m\AppData\Local\Microsoft\Edge\User Data"; Move-Item "$work\fox" "$m\AppData\Roaming\Mozilla\Firefox\Profiles\x1y2z3.default-release"

# Move this machine's developer tools out of the way (a rename), so C: looks more like a customer's.
foreach ($x in @(Get-ChildItem C:\hostedtoolcache\windows -Directory -ErrorAction SilentlyContinue | Where-Object Name -ne 'Python') + @(Get-Item C:\ghcup, C:\rtools45, C:\msys64, C:\Miniconda, C:\Strawberry, C:\Android, C:\vcpkg, C:\SDKs, C:\Modules, C:\ProgramData\chocolatey, C:\Users\runneradmin\.rustup, C:\Users\runneradmin\.cargo, C:\Users\runneradmin\.nuget -ErrorAction SilentlyContinue)) {
    try { Move-Item $x.FullName "$work\developer junk\$([guid]::NewGuid())" } catch { Write-Host "left in place: $($x.FullName)" }
}

Write-Host '=== the USB'
function Disk([string[]]$Lines) { "select vdisk file=`"D:\usb.vhdx`"", $Lines | ForEach-Object { $_ } | Set-Content "$work\dp.txt" -Encoding Ascii; diskpart /s "$work\dp.txt" | Out-Null }
"create vdisk file=`"D:\usb.vhdx`" maximum=60000 type=expandable" | Set-Content "$work\dp.txt" -Encoding Ascii; diskpart /s "$work\dp.txt" | Out-Null
Disk 'attach vdisk', 'create partition primary', 'format fs=exfat unit=32K quick label=SHOPUSB', 'assign letter=U'
Copy-Item $kit U:\windows-backup -Recurse
Write-Host ("U: {0:N1} GB, C: {1:N1} GB free" -f ((Get-Volume U).SizeRemaining / 1GB), ((Get-Volume C).SizeRemaining / 1GB))

# Answers typed at the prompts, in order. The rest of the lines are just Enter.
# Do not back up D: (this test machine's scratch disk) or U: (a virtual disk does not look like USB). Then: everyone's files, all the extra folders too, and U: is first in the drive list.
$first = @('n', 'n', 'all', 'all', '1', 'Smith/Margaret #42: "laptop"') + @('') * 20
$again = @('n', 'n', 'all', 'all', '1', 'y') + @('') * 20
$ux = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
function State { @((powercfg /getactivescheme), (powercfg /list | Out-String), (Get-ItemProperty $ux -ErrorAction SilentlyContinue | Out-String), @(Get-CimInstance Win32_ShadowCopy).Count, (Test-Path "$env:ProgramData\HonestBackup")) -join '|' }
function Start-Run([string[]]$Answers, [string]$Out) {
    $Answers | Set-Content "$work\answers.txt" -Encoding Ascii
    $script:cmd = Start-Process cmd.exe "/c powershell.exe -NoProfile -ExecutionPolicy Bypass -File U:\windows-backup\Backup.ps1 < $work\answers.txt > $Out 2>&1" -PassThru -WindowStyle Hidden
    [void]$script:cmd.Handle
}
function Wait-MidCopy([double]$MB) {
    $free = $null; $t = Get-Date
    while (-not $script:cmd.HasExited -and ((Get-Date) - $t).TotalMinutes -lt 30) {
        if (Get-Process robocopy -ErrorAction SilentlyContinue) { $now = (Get-Volume U).SizeRemaining; if (-not $free) { $free = $now }; if ($free - $now -gt $MB * 1MB) { return $true } }
        Start-Sleep -Milliseconds 200
    }
    $false
}
function Finish([int]$Minutes) { if (-not $script:cmd.WaitForExit($Minutes * 60000)) { Write-Host 'TIMED OUT'; taskkill /f /t /pid $script:cmd.Id | Out-Null; return $false }; $true }
function Show([string]$f) { Get-Content $f | Where-Object { $_.Trim() } | ForEach-Object { if ($_.Length -gt 230) { $_.Substring(0, 230) } else { $_ } } | Select-Object -Last 70 | Out-Host }
$clean = State

Write-Host '=== run 1: Ctrl+C partway'
Start-Run $first "$work\run1.txt"
Check 'run 1 got to copying' (Wait-MidCopy 1500)
$ps = (Get-CimInstance Win32_Process -Filter "ParentProcessId=$($script:cmd.Id) AND Name='powershell.exe'").ProcessId
powershell.exe -NoProfile -Command "Add-Type 'using System; using System.Runtime.InteropServices; public static class C { [DllImport(\`"kernel32\`")] public static extern bool FreeConsole(); [DllImport(\`"kernel32\`")] public static extern bool AttachConsole(int p); [DllImport(\`"kernel32\`")] public static extern bool SetConsoleCtrlHandler(IntPtr h, bool a); [DllImport(\`"kernel32\`")] public static extern bool GenerateConsoleCtrlEvent(int e, int g); }'; [void][C]::FreeConsole(); if (-not [C]::AttachConsole($ps)) { exit 9 }; [void][C]::SetConsoleCtrlHandler([IntPtr]::Zero, `$true); [void][C]::GenerateConsoleCtrlEvent(0, 0); Start-Sleep 1"
Write-Host "Ctrl+C sent ($LASTEXITCODE)"
$ended = Finish 3; Start-Sleep 2; Show "$work\run1.txt"
Check 'Ctrl+C ends the backup, and robocopy with it' ($ended -and -not (Get-Process robocopy -ErrorAction SilentlyContinue))
Check 'Ctrl+C puts sleep, update and snapshot settings back' ((State) -eq $clean)
$folder = @(Get-ChildItem U:\Backups -Directory)[0].FullName
Check 'folder says NOT FINISHED' (Test-Path "$folder\RESULT - NOT FINISHED.txt")

Write-Host '=== run 2: resume, then pull the USB out'
Start-Run $again "$work\run2.txt"
Check 'run 2 got to copying' (Wait-MidCopy 1000)
$t = Get-Date; Disk 'detach vdisk'; Write-Host "USB pulled, U: present: $(Test-Path U:\)"
$ended = Finish 5; Show "$work\run2.txt"
Write-Host ("ended {0:N0} seconds after the USB was pulled" -f ((Get-Date) - $t).TotalSeconds)
$txt = Get-Content "$work\run2.txt" -Raw
Check 'pulling the USB stops it with a clear message and DO NOT WIPE' ($ended -and $txt -like '*backup drive disappeared*' -and $txt -like '*DO NOT WIPE*')
Check 'settings are put back after the USB is pulled' ((State) -eq $clean)

Write-Host '=== run 3: plug it back in and finish'
Disk 'attach vdisk'; Start-Sleep 5
if (-not (Test-Path U:\)) { Disk 'select partition 1', 'assign letter=U'; Start-Sleep 3 }
$t = Get-Date; Start-Run $again "$work\run3.txt"
$ended = Finish 60; Show "$work\run3.txt"; Write-Host ("took {0:N0} minutes" -f ((Get-Date) - $t).TotalMinutes)
Check 'run 3 finished in the same folder' ($ended -and @(Get-ChildItem U:\Backups -Directory).Count -eq 1)
$res = Get-ChildItem "$folder\RESULT*"; Write-Host '--- result'; $r = Get-Content $res.FullName; $r | Select-Object -First 80 | Out-Host
Check 'verdict is READ BEFORE WIPING' (@($res).Count -eq 1 -and $res.Name -eq 'RESULT - READ BEFORE WIPING.txt')
Check 'settings are back at the end' ((State) -eq $clean)

Write-Host ('robocopy was started {0} times in all' -f @(Select-String -Path "$folder\Reports\Copy log.txt" -Pattern '^> robocopy').Count)
Write-Host '=== is it all there?'
Check 'File Explorer would show a folder per person, and no C folder' (@(Get-ChildItem "$folder\Files").Name -contains 'margaret' -and @(Get-ChildItem "$folder\Files").Name -notcontains 'C')
Check 'nothing in the backup is hidden' (-not (Get-ChildItem "$folder\Files", "$folder\Other files" -Recurse -Force | Where-Object { $_.Attributes -band [IO.FileAttributes]'Hidden, System' }))
$f = "$folder\Files"; $all = $r -join "`n"
Check "every one of Margaret's files is in the backup, checked separately" ((Py "$here\files.py" check "$f\margaret" "$work\margaret.json") -eq 0)
Check "every one of Dave's files is in the backup, checked separately" ((Py "$here\files.py" check "$f\dave" "$work\dave.json") -eq 0)
$pst.Close(); Check 'open Outlook file is whole' ((Get-FileHash "$f\margaret\Documents\Outlook.pst").Hash -eq (Get-FileHash "$m\Documents\Outlook.pst").Hash)
Check 'OneDrive: local file saved, 25 cloud files listed, none downloaded' ((Test-Path "$f\margaret\OneDrive\kept here.docx") -and -not (Test-Path "$f\margaret\OneDrive\cloud photo 1.jpg") -and @(Import-Csv "$folder\Reports\Cloud-only files.csv" | Where-Object Path -like '*cloud photo*').Count -eq 25 -and ((Get-Item "$m\OneDrive\cloud photo 1.jpg").Attributes -band [IO.FileAttributes]::Offline))
Import-Csv "$folder\Reports\Browsers.csv" | Format-Table -AutoSize | Out-String -Width 200 | Out-Host
$rows = Import-Csv "$folder\Reports\Browsers.csv" | Where-Object User -eq margaret
Check 'Chrome: 3 bookmarks saved, 3 passwords named as not saved' ([bool]($rows | Where-Object { $_.Browser -eq 'Chrome' -and $_.Bookmarks -eq 3 -and $_.Logins -eq 3 -and $_.'Passwords saved' -eq 'NO' }))
Check 'Edge: 3 bookmarks saved, 3 passwords named as not saved' ([bool]($rows | Where-Object { $_.Browser -eq 'Edge' -and $_.Bookmarks -eq 3 -and $_.Logins -eq 3 -and $_.'Passwords saved' -eq 'NO' }))
Check 'Firefox: bookmarks and 3 passwords saved' ([bool]($rows | Where-Object { $_.Browser -eq 'Firefox' -and [int]$_.Bookmarks -ge 3 -and $_.Logins -eq 3 -and $_.'Passwords saved' -like 'yes*' }) -and @(Select-String -Path "$folder\Browsers\margaret - Firefox*.html" -Pattern 'recipes\.example', 'cafe\.example', 'church\.example').Count -eq 3)
foreach ($h in Get-ChildItem "$folder\Browsers\margaret - [CE]*.html") { Check "a browser can import '$($h.Name)'" ((Py "$here\browsers.py" check-import "$work\import-$([guid]::NewGuid())" $h.FullName) -eq 0) }

Write-Host '=== pack for the other machines'
[void](New-Item -ItemType Directory -Force "$folder\Wi-Fi")
@'
<?xml version="1.0"?><WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1"><name>Smith Home</name><SSIDConfig><SSID><hex>536D69746820486F6D65</hex><name>Smith Home</name></SSID></SSIDConfig><connectionType>ESS</connectionType><connectionMode>auto</connectionMode><MSM><security><authEncryption><authentication>WPA2PSK</authentication><encryption>AES</encryption><useOneX>false</useOneX></authEncryption><sharedKey><keyType>passPhrase</keyType><protected>false</protected><keyMaterial>made up pass</keyMaterial></sharedKey></security></MSM></WLANProfile>
'@ | Set-Content "$folder\Wi-Fi\Wi-Fi-Smith Home.xml" -Encoding UTF8
Copy-Item "$work\margaret.json", "$work\dave.json" "$folder\"
$parts = @('Files\margaret', 'Files\dave', 'Other files\C\Users\margaret\AppData\Roaming\Mozilla', 'Browsers', 'Reports', 'Wi-Fi', 'Restore tools', 'SHA256SUMS.txt', 'margaret.json', 'dave.json') + @((Get-ChildItem "$folder\RESULT*").Name)
Check 'packed' ((Py "$here\ship.py" pack $folder "$env:GITHUB_WORKSPACE\sim.tar.gz" @parts) -eq 0)
[CloudFiles]::Unregister("$m\OneDrive")
Write-Host "`n$fails failed"; exit [int]($fails -gt 0)
