# Saved Wi-Fi networks, kept only when they will reconnect by themselves after the wipe.
# Uses Windows' own export and import. The exported files hold the passwords in plain text.

# Returns @{ Name; Problem } for a profile file. Problem is empty when it can be restored as is.
function Read-WifiProfile([string]$File) {
    $x = New-Object Xml.XmlDocument; $x.Load($File)
    $p = $x.WLANProfile; $sec = $p.MSM.security
    $why = ''
    if ($sec.authEncryption.useOneX -eq 'true') { $why = 'work or school sign-in, which Windows does not export' }
    elseif ($sec.sharedKey -and ($sec.sharedKey.protected -ne 'false' -or -not $sec.sharedKey.keyMaterial)) { $why = 'Windows did not give out its password' }
    elseif (-not $sec.sharedKey -and $sec.authEncryption.authentication -notin 'open', 'OWE') { $why = 'its password is missing' }
    [pscustomobject]@{ Name = [string]$p.name; Problem = $why }
}

# Returns @{ Saved; Missed; Unsure }: two lists of names, and a sentence when it is not clear whether there were any.
function Export-Wifi([string]$Dir, [string]$StoreDir = (Join-Path $env:ProgramData 'Microsoft\Wlansvc\Profiles\Interfaces')) {
    $r = [pscustomobject]@{ Saved = @(); Missed = @(); Unsure = '' }
    # What Windows has stored, read separately so a failed export cannot go unnoticed.
    $stored = @(Get-ChildItem -Path (Join-Path $StoreDir '*\*.xml') -Force -ErrorAction SilentlyContinue |
        ForEach-Object { try { [string](Read-WifiProfile $_.FullName).Name } catch { '' } } | Sort-Object -Unique)
    # Windows also keeps files there that are not networks, or that cannot be read. They have no name to report.
    $odd = $stored -contains ''; $stored = @($stored | Where-Object { $_ })
    [void](New-Item -ItemType Directory -Force $Dir)
    Get-ChildItem -LiteralPath $Dir -Filter *.xml | Remove-Item -Force
    $said = ''
    try { $said = (@(netsh wlan export profile "folder=$Dir" key=clear 2>&1) -join ' ').Trim() } catch { $said = $_.Exception.Message }
    foreach ($f in @(Get-ChildItem -LiteralPath $Dir -Filter *.xml)) {
        $p = Read-WifiProfile $f.FullName
        if ($p.Problem) { $r.Missed += "$($p.Name): $($p.Problem)"; Remove-Item -LiteralPath $f.FullName -Force }
        elseif ($r.Saved -contains $p.Name) { Remove-Item -LiteralPath $f.FullName -Force }   # same network on a second adapter
        else { $r.Saved += $p.Name }
    }
    foreach ($n in $stored) { if ($r.Saved -notcontains $n -and -not ($r.Missed -like "$([WildcardPattern]::Escape($n)): *")) { $r.Missed += "${n}: the export failed" } }
    if ($odd -and -not $r.Saved -and -not $r.Missed) { $r.Unsure = "Windows handed over no Wi-Fi networks, but it has a Wi-Fi record that could not be read. Look at Settings, Wi-Fi, Manage known networks before wiping. Windows said: $said" }
    if (-not $r.Saved) { Remove-Item -LiteralPath $Dir -Recurse -Force }
    $r
}

# Adds every saved network to this PC. Returns @{ Added; Failed }.
function Import-Wifi([string]$Dir) {
    $r = [pscustomobject]@{ Added = @(); Failed = @() }
    foreach ($f in @(Get-ChildItem -LiteralPath $Dir -Filter *.xml -ErrorAction SilentlyContinue)) {
        $n = (Read-WifiProfile $f.FullName).Name; $ok = $false
        # For everyone on the PC if allowed, otherwise for the signed-in user.
        foreach ($who in 'all', 'current') {
            try { [void](netsh wlan add profile "filename=$($f.FullName)" "user=$who" 2>&1); $ok = $LASTEXITCODE -eq 0 } catch { $ok = $false }
            if ($ok) { break }
        }
        if ($ok) { $r.Added += $n } else { $r.Failed += $n }
    }
    $r
}
