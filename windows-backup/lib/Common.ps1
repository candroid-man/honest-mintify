# Shared by Backup.ps1 and Restore-Windows.ps1. ASCII only: Windows PowerShell 5.1 misreads UTF-8 without a BOM.

function Say     ([string]$t, [string]$c = 'Gray') { Write-Host $t -ForegroundColor $c }
function Section ([string]$t) { Write-Host ''; Write-Host "== $t" -ForegroundColor Cyan }
function Good    ([string]$t) { Write-Host "   OK  $t" -ForegroundColor Green }
function Warn    ([string]$t) { Write-Host "   !!  $t" -ForegroundColor Yellow }
function Die     ([string]$t) { throw "STOP: $t" }

function Ask([string]$Question, [bool]$Default) {
    if ($Unattended) { return $Default }
    $hint = "(type y or n, then Enter. Enter alone = $(if ($Default) { 'yes' } else { 'no' }))"
    while ($true) {
        $a = (Read-Host "   ? $Question $hint").Trim()
        if ($a -eq '') { return $Default }
        if ($a -match '^(y|yes)$') { return $true }
        if ($a -match '^(n|no)$') { return $false }
    }
}

function Pick([string]$Question, [object[]]$Items, [scriptblock]$Label) {
    for ($i = 0; $i -lt $Items.Count; $i++) { Write-Host ("   {0}) {1}" -f ($i + 1), (& $Label $Items[$i])) }
    if ($Unattended) { return $Items[0] }
    while ($true) {
        $n = 0
        if ([int]::TryParse((Read-Host "   ? $Question Type a number from the list, then press Enter"), [ref]$n) -and $n -ge 1 -and $n -le $Items.Count) { return $Items[$n - 1] }
        Say "   Please type a number from 1 to $($Items.Count)." Yellow
    }
}

function Size([double]$b) {
    foreach ($u in 'B', 'KB', 'MB', 'GB') { if ($b -lt 1024) { return ('{0:0.#} {1}' -f $b, $u) }; $b /= 1024 }
    '{0:0.##} TB' -f $b
}

# Draws one live line until the worker finishes. $Total 0 means "no percentage yet".
function Watch-Worker($Worker, [double]$Total, [scriptblock]$Done, [scriptblock]$Extra) {
    $Worker.Start()
    $sw = [Diagnostics.Stopwatch]::StartNew(); $marks = New-Object Collections.Queue; $lastPrint = -10.0
    $top = 0.0
    $live = -not [Console]::IsOutputRedirected
    try {
        while ($true) {
            $running = $Worker.Running
            $now = $sw.Elapsed.TotalSeconds; $d = [math]::Max($top, [double](& $Done)); $top = $d
            $marks.Enqueue(@($now, $d)); while ($marks.Count -gt 40) { [void]$marks.Dequeue() }
            $old = $marks.Peek(); $rate = if ($now - $old[0] -gt 0.5) { [math]::Max(0, ($d - $old[1]) / ($now - $old[0])) } else { 0 }
            $line = ''
            if ($Total -gt 0) {
                $p = [math]::Min(1.0, $d / $Total);   # 1.0, not 1: a whole number makes PowerShell round this to 0 or 1
                $fill = [int][math]::Floor($p * 24)
                $eta = if ($rate -gt 0) { [TimeSpan]::FromSeconds([math]::Min(359999, ($Total - [math]::Min($d, $Total)) / $rate)) } else { $null }
                $left = if ($eta) { '{0:00}:{1:mm\:ss} left' -f [math]::Floor($eta.TotalHours), $eta } else { '--:--:-- left' }
                $line = '[{0}{1}] {2,5:0.0}%  {3} of {4}  {5}/s  {6}  ' -f ('#' * $fill), ('-' * (24 - $fill)), ($p * 100), (Size ([math]::Min($d, $Total))), (Size $Total), (Size $rate), $left
            }
            $line += (& $Extra)
            if ($live) {
                $w = 100; try { $w = [Console]::WindowWidth - 1 } catch { }
                $room = $w - $line.Length - 1; $cur = [string]$Worker.Current
                if ($room -gt 12) { if ($cur.Length -gt $room) { $cur = '...' + $cur.Substring($cur.Length - $room + 3) }; $line += ' ' + $cur }
                if ($line.Length -gt $w) { $line = $line.Substring(0, $w) }
                Write-Host -NoNewline ("`r" + $line.PadRight($w))
            } elseif ($now - $lastPrint -gt 10 -or -not $running) { Write-Host $line; $lastPrint = $now }
            if (-not $running) { break }
            Start-Sleep -Milliseconds 300
        }
    } finally { if ($Worker.Running) { $Worker.Cancel() } }   # Ctrl+C lands here
    if ($live) { Write-Host '' }
    if ($Worker.Fatal) { Die $Worker.Fatal }
}

function Import-Core {
    if (-not ('HonestBackup.Util' -as [type])) { Add-Type -Path (Join-Path $PSScriptRoot 'Core.cs') -ErrorAction Stop }
    [HonestBackup.Util]::ExposePlaceholders()
    [HonestBackup.Util]::DisableQuickEdit()
    [void][HonestBackup.Util]::EnablePrivilege('SeBackupPrivilege')
    [void][HonestBackup.Util]::EnablePrivilege('SeRestorePrivilege')
}

function Assert-Admin {
    $me = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { Die 'Run this as administrator (use the .cmd file).' }
}
