# What gets saved. First what is never worth keeping, then (at the end) the main folders. Anything in
# neither list is measured and shown as an extra, so nothing unfamiliar disappears without being seen.
# Paths are below the drive root, * matches inside one folder name, case does not matter.

$SkipFolders = @(
    # Windows itself
    'Windows', '$Recycle.Bin', 'System Volume Information', 'Recovery', 'PerfLogs', 'Config.Msi', 'MSOCache'
    '$WinREAgent', '$Windows.~BT', '$Windows.~WS', '$SysReset', '$GetCurrent', 'Windows10Upgrade', 'ESD', 'Documents and Settings'
    'Users\Default', 'Users\defaultuser0', 'Users\WDAGUtilityAccount'
    'NVIDIA\DisplayDriver'
    'Program Files*\Steam\*'     # games and their caches; saved games in userdata are kept below
    # Shared app data that Windows and installers rebuild
    'ProgramData\Package Cache', 'ProgramData\USOShared', 'ProgramData\USOPrivate', 'ProgramData\Packages', 'ProgramData\HonestBackup'
    'ProgramData\Microsoft\Windows Defender', 'ProgramData\Microsoft\Search', 'ProgramData\Microsoft\Diagnosis'
    'ProgramData\Microsoft\EdgeUpdate', 'ProgramData\Microsoft\ClickToRun'
    'ProgramData\Microsoft\Windows\WER', 'ProgramData\Microsoft\Windows\Caches', 'ProgramData\Microsoft\Windows\AppRepository'
    'ProgramData\Microsoft\Windows\SystemData', 'ProgramData\Microsoft\Windows\ClipSVC'
    # Per-user caches and temporary files
    'Users\*\AppData\Local\Temp', 'Users\*\AppData\Local\CrashDumps', 'Users\*\AppData\Local\D3DSCache', 'Users\*\AppData\Local\Package Cache'
    'Users\*\AppData\Local\Microsoft\WindowsApps'
    'Users\*\AppData\Local\Microsoft\Windows\INetCache', 'Users\*\AppData\Local\Microsoft\Windows\WebCache'
    'Users\*\AppData\Local\Microsoft\Windows\Temporary Internet Files', 'Users\*\AppData\Local\Microsoft\Windows\Explorer'
    'Users\*\AppData\Local\Microsoft\Windows\WER', 'Users\*\AppData\Local\Microsoft\Windows\Caches'
    'Users\*\AppData\Local\NVIDIA\DXCache', 'Users\*\AppData\Local\NVIDIA\GLCache', 'Users\*\AppData\Local\AMD\DxCache'
    'Users\*\AppData\Local\npm-cache', 'Users\*\AppData\Local\pip\cache'
    'Users\*\AppData\Local\Packages\*\AC', 'Users\*\AppData\Local\Packages\*\TempState'
    'Users\*\AppData\Local\Mozilla\Firefox\Profiles\*\cache2', 'Users\*\AppData\Local\Mozilla\Firefox\Profiles\*\startupCache'
)
# Browser caches (bookmarks, history and extensions in the same folders are kept)
foreach ($b in 'Google\Chrome', 'Microsoft\Edge', 'BraveSoftware\Brave-Browser', 'Vivaldi', 'Chromium') {
    foreach ($c in 'ShaderCache', 'GrShaderCache', 'GraphiteDawnCache', 'Crashpad', 'component_crx_cache', 'extensions_crx_cache',
        '*\Cache', '*\Code Cache', '*\GPUCache', '*\DawnCache', '*\DawnGraphiteCache', '*\DawnWebGPUCache',
        '*\Service Worker\CacheStorage', '*\Service Worker\ScriptCache') { $SkipFolders += "Users\*\AppData\Local\$b\User Data\$c" }
}

# Installed programs cannot be copied back, but old accounting and shop software likes to keep its
# data next to the program. In these folders only files with the types below are kept.
$DataOnlyFolders = 'Program Files', 'Program Files (x86)', 'Windows.old'
$KeepFolders     = 'Windows.old\Users', 'Program Files (x86)\Steam\userdata', 'Program Files\Steam\userdata'
$DataTypes       = '.doc', '.docx', '.xls', '.xlsx', '.xlsm', '.ppt', '.pptx', '.pdf', '.rtf', '.odt', '.ods', '.csv', '.pst', '.eml',
                   '.mdb', '.accdb', '.dbf', '.fdb', '.mdf', '.ldf', '.qbw', '.qbb', '.qbm', '.qdf', '.tax', '.bak', '.jpg', '.jpeg', '.heic',
                   '.mp4', '.mov', '.mp3', '.sav', '.save'

$SkipFiles  = 'pagefile.sys', 'swapfile.sys', 'hiberfil.sys', 'DumpStack.log', 'DumpStack.log.tmp', 'bootmgr', 'BOOTNXT'

# Always saved from the folder of each person on the PC, along with loose files in it.
$MainFolders = 'Desktop', 'Documents', 'Downloads', 'Pictures', 'Music', 'Videos', 'Favorites', 'Contacts', '3D Objects',
               'OneDrive*', 'Dropbox*', 'Google Drive*', 'My Drive*', 'iCloudDrive', 'iCloudPhotos', 'iCloud Photos', 'Creative Cloud Files*', 'Box', 'MEGA*', 'Nextcloud', 'Proton Drive',
               'AppData\Roaming\Mozilla\Firefox'     # the only way to carry Firefox passwords over

# Shown apart from the rest because a wipe would really hurt: these exist nowhere else.
$Precious = [ordered]@{
    'AppData\Roaming\Thunderbird' = 'Thunderbird email'
    'AppData\Local\Microsoft\Outlook' = 'Outlook email, may exist only on this PC'
    'AppData\Roaming\Apple Computer\MobileSync' = 'iPhone or iPad backups'
    'Apple\MobileSync' = 'iPhone or iPad backups'
    'AppData\Local\Packages\Microsoft.MicrosoftStickyNotes_8wekyb3d8bbwe' = 'Sticky Notes'
}

# Games on any drive are extras too.
$GameFolders = 'SteamLibrary', '*\SteamLibrary', 'XboxGames', 'Epic Games', 'Games'

# People with a real account. Other folders in C:\Users are leftovers, or were made by hand.
function Get-People([string]$Live, [bool]$Test) {
    $real = @{}
    foreach ($k in Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -ErrorAction SilentlyContinue) {
        $p = [string]$k.GetValue('ProfileImagePath'); if ($k.PSChildName -match '^S-1-(5-21|12-1)-[\d-]+$') { $real[$p.ToLower()] = $k.PSChildName }
    }
    foreach ($d in Get-ChildItem -LiteralPath (Join-Path $Live 'Users') -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -notin 'Default', 'Default User', 'All Users', 'Public', 'defaultuser0', 'WDAGUtilityAccount' }) {
        $hive = Get-Item -LiteralPath (Join-Path $d.FullName 'NTUSER.DAT') -Force -ErrorAction SilentlyContinue
        $sid = $real[$d.FullName.ToLower()]
        [pscustomobject]@{ Name = $d.Name; FullName = $d.FullName; Sid = $sid; Account = $(if ($Test) { [bool]$hive } else { [bool]$sid }); Used = $(if ($hive) { $hive.LastWriteTime } else { $null }) }
    }
}

# Returns the main and extra rules for the Windows drive.
function Get-MainRules($Chosen, [string[]]$MovedFolders, [bool]$FoldersOnly) {
    $main = @('Users') + @($MovedFolders | Where-Object { $_ }); $extra = @('*', 'ProgramData\*', 'Program Files\*', 'Program Files (x86)\*', 'Users\*')
    $main += 'Users\Public'
    foreach ($p in $Chosen) {
        $main += "Users\$($p.Name)"; $extra += "Users\$($p.Name)\*"
        $main += $MainFolders | Where-Object { -not $FoldersOnly -or $_ -notlike 'AppData\*' } | ForEach-Object { "Users\$($p.Name)\$_" }; $extra += $Precious.Keys | ForEach-Object { "Users\$($p.Name)\$_" }
    }
    @{ Main = [string[]]$main; Extra = [string[]]$extra }
}

function Get-ExtraLabel([string]$Path, $People) {
    foreach ($k in $Precious.Keys) { if ($Path -like "*\Users\*\$k") { return $Precious[$k] } }
    if ($Path -match '\\Users\\([^\\]+)$') { $n = $Matches[1]; return $(if ($People | Where-Object { $_.Name -eq $n -and $_.Account }) { 'another person on this PC' } else { 'no account uses this folder' }) }
    if ($Path -like '*\Users\*\AppData') { return 'app settings (bookmarks and Firefox are saved anyway)' }
    if ($Path -like '*\Windows.old') { return 'previous Windows, can hold old personal files' }
    if ($Path -like '*:\Program Files*\*' -or $Path -like '*\Program Files*\*') { return 'document-type files of a program' }
    ''
}
