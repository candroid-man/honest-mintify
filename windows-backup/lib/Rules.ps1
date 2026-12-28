# What gets left behind. Everything NOT listed here is copied, so anything unfamiliar is kept.
# Paths are below the drive root, * matches inside one folder name, case does not matter.

$SkipFolders = @(
    # Windows itself
    'Windows', '$Recycle.Bin', 'System Volume Information', 'Recovery', 'PerfLogs', 'Config.Msi', 'MSOCache'
    '$WinREAgent', '$Windows.~BT', '$Windows.~WS', '$SysReset', '$GetCurrent', 'Windows10Upgrade', 'ESD', 'Documents and Settings'
    'Users\Default', 'Users\defaultuser0', 'Users\WDAGUtilityAccount'
    'NVIDIA\DisplayDriver'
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

# Only with -SkipGames
$GameFolders = 'SteamLibrary\steamapps\common', 'Games\SteamLibrary\steamapps\common', 'XboxGames', 'Epic Games', 'Games\Epic Games'
