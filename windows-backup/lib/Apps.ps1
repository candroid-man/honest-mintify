# Lists the programs people actually use. Whatever gets filtered out goes in a second list,
# so a wrong guess here never hides anything.

$AppNoise = 'Visual C\+\+|\.NET (Framework|Runtime|Host|SDK|Core)|Windows Desktop Runtime|ASP\.NET|WebView2|Windows SDK|Windows Software Development Kit|vs_|' +
    'Update Helper|Updater?$|Maintenance Service|Update for |Security Update|Hotfix|\(KB\d+\)|^KB\d+|Redistributable|Runtime Package|Windows App Runtime|' +
    'DirectX|OpenAL|Vulkan Run|PhysX|Driver|Chipset|Realtek|Synaptics|Bonjour|Apple (Application|Mobile Device) Support|Office 16 Click-to-Run|' +
    'Windows PC Health|Microsoft Update Health|Teams Machine-Wide|Language Pack|Proofing|MSXML|XNA Framework|Launcher Prerequisites|^Microsoft OneDrive$|^Microsoft Edge( Update)?$'
$StoreNoise = '^(Microsoft\.(?!MinecraftUWP|Office\.OneNote|MicrosoftStickyNotes|Todos|PowerBI|RemoteDesktop|WhiteboardApp|SkypeApp)|MicrosoftWindows|MicrosoftCorporationII|Windows|windows|NcsiUwpApp|c5e2524a|1527c705|E2A4F912|F46D4000|InputApp|AppUp\.|RealtekSemi|NVIDIACorp|AdvancedMicroDevices|DolbyLaboratories|SynapticsIncorporated)'

# What to tell a customer who is moving to Linux Mint. First match wins.
$OnMint = @(
    @('Google Chrome', 'Available for Mint'), @('Mozilla Firefox', 'Already on Mint'), @('Brave', 'Available for Mint'), @('Opera|Vivaldi', 'Available for Mint'),
    @('LibreOffice', 'Already on Mint'), @('ONLYOFFICE', 'Available for Mint'), @('Microsoft (365|Office)|Office \d{2}', 'No. Use LibreOffice, ONLYOFFICE or office.com'),
    @('QuickBooks|Quicken|TurboTax|H&R Block|Sage |Peachtree', 'NO. Talk to the customer before choosing Mint'),
    @('Photoshop|Lightroom|Illustrator|InDesign|Premiere|After Effects|AutoCAD|SolidWorks|Fusion', 'NO. Talk to the customer before choosing Mint'),
    @('Acrobat|Foxit', 'No. Mint has a PDF viewer built in'), @('iTunes|iCloud', 'NO. Matters if they sync or back up an iPhone'),
    @('VLC|Audacity|GIMP|Inkscape|Blender|OBS Studio|HandBrake|Krita|FileZilla|KeePass|Bitwarden|1Password|Thunderbird', 'Available for Mint'),
    @('Zoom|Spotify|Discord|Slack|Telegram|Signal|Steam$|Dropbox|TeamViewer|AnyDesk|Visual Studio Code|Minecraft', 'Available for Mint'),
    @('WhatsApp|Netflix|Skype|Microsoft Teams', 'Use the website'), @('Epic Games|Roblox|Battle\.net|EA app|Riot|VALORANT|Fortnite', 'Unreliable or no. Ask the customer'),
    @('Norton|McAfee|Avast|AVG|Malwarebytes|Webroot|Bitdefender|CCleaner|WinRAR|7-Zip', 'Not needed on Mint')
)

function Export-Apps([string]$OutDir) {
    $keys = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')
    $keys += Get-ChildItem Registry::HKEY_USERS -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^S-1-(5-21|12-1)-[\d-]+$' } |
        ForEach-Object { "Registry::HKEY_USERS\$($_.PSChildName)\Software\Microsoft\Windows\CurrentVersion\Uninstall" }
    $all = @(foreach ($k in $keys) {
        foreach ($i in @(Get-ChildItem $k -ErrorAction SilentlyContinue)) {
            $p = Get-ItemProperty -LiteralPath $i.PSPath -ErrorAction SilentlyContinue
            if (-not $p.DisplayName) { continue }
            $noise = $p.SystemComponent -eq 1 -or $p.ParentKeyName -or $p.DisplayName -match $AppNoise
            [pscustomobject]@{ Name = $p.DisplayName; Version = $p.DisplayVersion; Publisher = $p.Publisher; Kind = 'Desktop'; Installed = $p.InstallDate; Noise = [bool]$noise }
        }
    })
    try {
        $all += @(Get-AppxPackage -AllUsers -ErrorAction Stop | Where-Object { -not $_.IsFramework -and -not $_.IsResourcePackage } | ForEach-Object {
            $n = $_.Name
            [pscustomobject]@{ Name = ($n -replace '^[^.]+\.', ''); Version = [string]$_.Version; Publisher = ($_.Publisher -replace '^CN=("?)([^,"]+).*', '$2'); Kind = 'Store'; Installed = ''; Noise = ($n -match $StoreNoise -or $_.SignatureKind -eq 'System') }
        })
    } catch { Warn "Store apps could not be listed: $($_.Exception.Message)" }
    $all = @($all | Sort-Object Name, Version -Unique)
    $apps = @($all | Where-Object { -not $_.Noise } | ForEach-Object {
        $a = $_; $m = @($OnMint | Where-Object { $a.Name -match $_[0] } | Select-Object -First 1)
        $a | Select-Object Name, Version, Publisher, Kind, Installed, @{ n = 'On Linux Mint'; e = { if ($m) { $m[0][1] } else { 'Check' } } }
    })
    $apps | Export-Csv (Join-Path $OutDir 'Apps.csv') -NoTypeInformation -Encoding UTF8
    $all | Where-Object Noise | Select-Object Name, Version, Publisher, Kind | Export-Csv (Join-Path $OutDir 'Apps - filtered out.csv') -NoTypeInformation -Encoding UTF8
    # Lets "winget import" reinstall whatever winget knows about.
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        try { [void](winget export -o (Join-Path $OutDir 'winget-apps.json') --accept-source-agreements --disable-interactivity 2>&1) } catch { }
    }
    $apps
}
