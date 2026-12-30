# Keeps Windows quiet during the backup and puts every setting back afterwards. What was changed is
# written to disk first, so if the window is closed or the power goes, the next run cleans up.

$StateDir  = Join-Path $env:ProgramData 'HonestBackup'
$StateFile = Join-Path $StateDir 'state.json'
$UxKey = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
$AuKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'

function Save-State($s) { [void](New-Item -ItemType Directory -Force $StateDir); $s | ConvertTo-Json -Depth 4 | Set-Content -Encoding UTF8 $StateFile }

function Start-Protection {
    $s = [ordered]@{ OldScheme = $null; TempScheme = $null; Services = @(); Ux = @{}; AuKeyExisted = (Test-Path $AuKey); NoReboot = $null; Shadows = @(); Links = @() }

    # Sleep: hold Windows awake, and use a throwaway power plan where the lid and power button do nothing.
    [HonestBackup.KeepAwake]::Start()
    if ((powercfg /getactivescheme | Out-String) -match '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}') {
        $s.OldScheme = $Matches[0]
        if ((powercfg /duplicatescheme $s.OldScheme | Out-String) -match '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}') {
            $s.TempScheme = $Matches[0]
            Save-State $s
            [void](powercfg /changename $s.TempScheme 'Honest Backup (temporary)' 2>&1)
            foreach ($x in 'SUB_BUTTONS LIDACTION', 'SUB_BUTTONS PBUTTONACTION', 'SUB_BUTTONS SBUTTONACTION', 'SUB_SLEEP STANDBYIDLE', 'SUB_SLEEP HIBERNATEIDLE', 'SUB_DISK DISKIDLE') {
                $g, $k = $x.Split(' ')
                [void](powercfg /setacvalueindex $s.TempScheme $g $k 0 2>&1); [void](powercfg /setdcvalueindex $s.TempScheme $g $k 0 2>&1)
            }
            [void](powercfg /setactive $s.TempScheme 2>&1)
        }
    }

    # Updates: pause them the way the Settings app does, block the automatic restart, stop the services.
    $from = (Get-Date).ToUniversalTime(); $to = $from.AddDays(2)
    foreach ($n in 'PauseUpdatesStartTime', 'PauseFeatureUpdatesStartTime', 'PauseQualityUpdatesStartTime', 'PauseUpdatesExpiryTime', 'PauseFeatureUpdatesEndTime', 'PauseQualityUpdatesEndTime') {
        $s.Ux[$n] = (Get-ItemProperty $UxKey -Name $n -ErrorAction SilentlyContinue).$n
    }
    $s.NoReboot = (Get-ItemProperty $AuKey -Name NoAutoRebootWithLoggedOnUsers -ErrorAction SilentlyContinue).NoAutoRebootWithLoggedOnUsers
    $s.Services = @(Get-Service wuauserv, UsoSvc, BITS, DoSvc -ErrorAction SilentlyContinue | Where-Object Status -eq 'Running' | ForEach-Object Name)
    Save-State $s
    if (-not (Test-Path $UxKey)) { [void](New-Item -Force $UxKey) }
    foreach ($n in @($s.Ux.Keys)) {
        $v = if ($n -like '*StartTime') { $from } else { $to }
        Set-ItemProperty $UxKey -Name $n -Value $v.ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
    if (-not $s.AuKeyExisted) { [void](New-Item -Force $AuKey) }
    Set-ItemProperty $AuKey -Name NoAutoRebootWithLoggedOnUsers -Value 1 -Type DWord
    foreach ($n in $s.Services) { Stop-Service $n -Force -NoWait -ErrorAction SilentlyContinue }
    $s
}

function Stop-Protection {
    [HonestBackup.KeepAwake]::Stop()
    if (-not (Test-Path $StateFile)) { return }
    $s = Get-Content -Raw -Encoding UTF8 $StateFile | ConvertFrom-Json
    foreach ($l in @($s.Links))   { if ($l -and (Test-Path -LiteralPath $l)) { [void](cmd /c rmdir "$l" 2>&1) } }
    foreach ($i in @($s.Shadows)) { if ($i) { Get-CimInstance Win32_ShadowCopy -Filter "ID='$i'" -ErrorAction SilentlyContinue | Remove-CimInstance -ErrorAction SilentlyContinue } }
    if ($s.TempScheme) { [void](powercfg /setactive $s.OldScheme 2>&1); [void](powercfg /delete $s.TempScheme 2>&1) }
    foreach ($p in $s.Ux.PSObject.Properties) {
        if ($null -eq $p.Value) { Remove-ItemProperty $UxKey -Name $p.Name -ErrorAction SilentlyContinue }
        else {
            # ConvertFrom-Json can turn the timestamp into a date; write it back in Windows' own format.
            $v = if ($p.Value -is [datetime]) { $p.Value.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') } else { $p.Value }
            Set-ItemProperty $UxKey -Name $p.Name -Value $v
        }
    }
    if (Test-Path $AuKey) {
        if ($null -ne $s.NoReboot) { Set-ItemProperty $AuKey -Name NoAutoRebootWithLoggedOnUsers -Value $s.NoReboot -Type DWord }
        else { Remove-ItemProperty $AuKey -Name NoAutoRebootWithLoggedOnUsers -ErrorAction SilentlyContinue }
        if (-not $s.AuKeyExisted) { Remove-Item $AuKey -ErrorAction SilentlyContinue }
    }
    foreach ($n in @($s.Services)) { if ($n) { Start-Service $n -ErrorAction SilentlyContinue } }
    # Not recursive on purpose: a leftover snapshot link must never be followed by a delete.
    Remove-Item $StateFile -Force -ErrorAction SilentlyContinue
    [void](cmd /c rmdir "$StateDir" 2>&1)
}

# Freezes a copy of the drive (Volume Shadow Copy), so files in use such as Outlook mail are copied
# whole, and nothing changes between copying and checking. Returns $null if Windows refuses.
function New-Snapshot([string]$Drive, $State) {
    try {
        $r = Invoke-CimMethod -ClassName Win32_ShadowCopy -MethodName Create -Arguments @{ Volume = "$Drive\"; Context = 'ClientAccessible' } -ErrorAction Stop
        if ($r.ReturnValue -ne 0) { throw "error code $($r.ReturnValue)" }
        $State.Shadows += $r.ShadowID; Save-State $State
        $dev = (Get-CimInstance Win32_ShadowCopy -Filter "ID='$($r.ShadowID)'").DeviceObject
        $link = Join-Path $StateDir ('snap-' + $Drive.TrimEnd(':'))
        $State.Links += $link; Save-State $State
        [void](cmd /c mklink /d "$link" "$dev\" 2>&1)
        if (-not (Test-Path "$link\")) { throw 'the snapshot could not be opened' }
        [pscustomobject]@{ Device = "$dev\"; Link = $link }
    } catch { Warn "No snapshot of ${Drive}: $($_.Exception.Message). Copying live files instead; close all open programs."; $null }
}
