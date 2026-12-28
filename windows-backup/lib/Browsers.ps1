# Bookmarks, and a guided password export.
#
# Passwords in Chrome, Edge and friends are encrypted with keys that die with the old Windows
# install, so copying the browser folder does NOT bring them back. The only dependable way is the
# browser's own export, which the customer unlocks with their PIN. This file counts how many logins
# each browser holds, walks you through that export, and says plainly what was not captured.
# It never decrypts anything itself. Firefox is different: its profile files carry over as they are.

$Chromium = @(
    @{ Name = 'Chrome';  Path = 'Local\Google\Chrome\User Data';               Page = 'chrome://password-manager/settings'; How = 'next to "Export passwords" click "Download file"' }
    @{ Name = 'Edge';    Path = 'Local\Microsoft\Edge\User Data';              Page = 'edge://settings/passwords';          How = 'open the ... menu on the Passwords page, then "Export passwords"' }
    @{ Name = 'Brave';   Path = 'Local\BraveSoftware\Brave-Browser\User Data'; Page = 'brave://password-manager/settings';  How = 'next to "Export passwords" click "Download file"' }
    @{ Name = 'Vivaldi'; Path = 'Local\Vivaldi\User Data';                     Page = 'chrome://password-manager/settings'; How = 'next to "Export passwords" click "Download file"' }
    @{ Name = 'Opera';   Path = 'Roaming\Opera Software\Opera Stable';         Page = 'opera://password-manager/settings';  How = 'next to "Export passwords" click "Download file"' }
    @{ Name = 'Opera GX'; Path = 'Roaming\Opera Software\Opera GX Stable';     Page = 'opera://password-manager/settings';  How = 'next to "Export passwords" click "Download file"' }
)

function SafeName([string]$t) { ($t -replace '[\\/:*?"<>|\x00-\x1f]', '_').Trim(' .') }
function Html([string]$t) { [Net.WebUtility]::HtmlEncode($t) }

# Queries a private copy, because the browser may have the original open.
function Read-Db([string]$File, $Src, [string]$Sql) {
    $tmp = Join-Path $env:TEMP ('hb-' + [guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory $tmp)
    try {
        foreach ($x in '', '-wal') {
            if (-not (Test-Path -LiteralPath "$File$x")) { continue }
            $err = 'no snapshot'
            if ($Src.Snap) { $err = [HonestBackup.Util]::Copy($Src.Snap + "$File$x".Substring($Src.Live.Length), "\\?\$tmp\db$x") }
            if ($err) { $err = [HonestBackup.Util]::Copy([HonestBackup.Util]::Long("$File$x"), "\\?\$tmp\db$x") }
            if ($err) { throw $err }
        }
        , [HonestBackup.Sqlite]::Query("$tmp\db", $Sql)
    } finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

function Write-BookmarkFile([string]$Path, [string[]]$Body) {
    $head = '<!DOCTYPE NETSCAPE-Bookmark-file-1>', '<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">', '<TITLE>Bookmarks</TITLE>', '<H1>Bookmarks</H1>', '<DL><p>'
    [IO.File]::WriteAllLines($Path, [string[]]($head + $Body + '</DL><p>'), (New-Object Text.UTF8Encoding $false))
}

function ConvertFrom-ChromiumNode($n) {
    if ($n.type -eq 'url') { '<DT><A HREF="{0}">{1}</A>' -f (Html $n.url), (Html $n.name) }
    elseif ($n.children) {
        '<DT><H3>{0}</H3>' -f (Html $n.name); '<DL><p>'
        foreach ($c in $n.children) { ConvertFrom-ChromiumNode $c }
        '</DL><p>'
    }
}

function ConvertFrom-FirefoxRows($rows) {
    # columns: id, parent, type (1 link, 2 folder), title, url, guid
    $kids = @{}
    foreach ($r in $rows) { if (-not $kids.ContainsKey($r[1])) { $kids[$r[1]] = New-Object Collections.ArrayList }; [void]$kids[$r[1]].Add($r) }
    $names = @{ 'menu________' = 'Bookmarks Menu'; 'toolbar_____' = 'Bookmarks Toolbar'; 'unfiled_____' = 'Other Bookmarks'; 'mobile______' = 'Mobile Bookmarks' }
    $walk = {
        param($id)
        foreach ($r in $kids[$id]) {
            if ($r[5] -eq 'tags________') { continue }
            if ($r[2] -eq '1' -and $r[4] -and $r[4] -notlike 'place:*') { '<DT><A HREF="{0}">{1}</A>' -f (Html $r[4]), (Html $(if ($r[3]) { $r[3] } else { $r[4] })) }
            elseif ($r[2] -eq '2' -and $kids.ContainsKey($r[0])) {
                '<DT><H3>{0}</H3>' -f (Html $(if ($names[$r[5]]) { $names[$r[5]] } else { $r[3] })); '<DL><p>'
                & $walk $r[0]
                '</DL><p>'
            }
        }
    }
    $root = $rows | Where-Object { $_[5] -eq 'root________' } | Select-Object -First 1
    if ($root) { & $walk $root[0] }
}

# Writes bookmark files and returns one row per browser profile with its saved-login count.
function Export-Browsers([object[]]$Users, $Src, [string]$OutDir) {
    foreach ($u in $Users) {
        foreach ($b in $Chromium) {
            $base = Join-Path (Join-Path $u.FullName 'AppData') $b.Path
            if (-not (Test-Path -LiteralPath $base)) { continue }
            # Chrome keeps profiles in subfolders; Opera keeps its main one in the folder itself.
            $dirs = @(Get-Item -LiteralPath $base -Force) + @(Get-ChildItem -LiteralPath $base -Directory -Force -ErrorAction SilentlyContinue)
            $labels = @{}
            try { (Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $base 'Local State') -ErrorAction Stop | ConvertFrom-Json).profile.info_cache.PSObject.Properties | ForEach-Object { $labels[$_.Name] = $_.Value.name } } catch { }
            foreach ($d in $dirs) {
                $marks = Join-Path $d.FullName 'Bookmarks'
                $dbs = @('Login Data', 'Login Data For Account' | ForEach-Object { Join-Path $d.FullName $_ } | Where-Object { Test-Path -LiteralPath $_ })
                if (-not $dbs -and -not (Test-Path -LiteralPath $marks)) { continue }
                $row = [pscustomobject]@{ User = $u.Name; Browser = $b.Name; Folder = $d.Name; Profile = $(if ($labels[$d.Name]) { $labels[$d.Name] } else { $d.Name })
                    Logins = 0; Bookmarks = 0; Captured = 'none saved'; CsvRows = $null; Note = ''; Page = $b.Page; How = $b.How }
                foreach ($db in $dbs) {
                    try { $row.Logins += [int](Read-Db $db $Src 'SELECT count(*) FROM logins WHERE blacklisted_by_user=0')[0][0] }
                    catch { $row.Logins = -1; $row.Note = "could not count saved passwords: $($_.Exception.Message)"; break }
                }
                if ($row.Logins -ne 0) { $row.Captured = 'NO' }
                if (Test-Path -LiteralPath $marks) {
                    try {
                        $roots = (Get-Content -Raw -Encoding UTF8 -LiteralPath $marks | ConvertFrom-Json).roots
                        $body = @(foreach ($p in $roots.PSObject.Properties) { if ($p.Value.children) { ConvertFrom-ChromiumNode $p.Value } })
                        $row.Bookmarks = @($body | Where-Object { $_ -like '<DT><A *' }).Count
                        if ($row.Bookmarks) { Write-BookmarkFile (Join-Path $OutDir ((SafeName "$($u.Name) - $($b.Name) - $($row.Profile) ($($d.Name))") + ' - bookmarks.html')) $body }
                    } catch { $row.Bookmarks = -1; $row.Note += " bookmarks could not be converted: $($_.Exception.Message)" }
                }
                $row
            }
        }
        $ff = Join-Path $u.FullName 'AppData\Roaming\Mozilla\Firefox\Profiles'
        foreach ($d in @(Get-ChildItem -LiteralPath $ff -Directory -Force -ErrorAction SilentlyContinue)) {
            $places = Join-Path $d.FullName 'places.sqlite'; $logins = Join-Path $d.FullName 'logins.json'
            if (-not (Test-Path -LiteralPath $places) -and -not (Test-Path -LiteralPath $logins)) { continue }
            $row = [pscustomobject]@{ User = $u.Name; Browser = 'Firefox'; Folder = $d.Name; Profile = $d.Name; Logins = 0; Bookmarks = 0; Captured = 'none saved'; CsvRows = $null; Note = ''; Page = ''; How = '' }
            if (Test-Path -LiteralPath $logins) {
                try { $row.Logins = @((Get-Content -Raw -Encoding UTF8 -LiteralPath $logins | ConvertFrom-Json).logins).Count } catch { $row.Logins = -1 }
                if ($row.Logins -ne 0) {
                    if (Test-Path -LiteralPath (Join-Path $d.FullName 'key4.db')) { $row.Captured = 'yes, with the profile'; $row.Note = 'if a Primary Password was set, the customer needs it' }
                    else { $row.Captured = 'NO'; $row.Note = 'key4.db is missing, so the passwords cannot be opened' }
                }
            }
            if (Test-Path -LiteralPath $places) {
                try {
                    $rows = Read-Db $places $Src 'SELECT b.id,b.parent,b.type,b.title,p.url,b.guid FROM moz_bookmarks b LEFT JOIN moz_places p ON p.id=b.fk ORDER BY b.parent,b.position'
                    $body = @(ConvertFrom-FirefoxRows $rows); $row.Bookmarks = @($body | Where-Object { $_ -like '<DT><A *' }).Count
                    if ($row.Bookmarks) { Write-BookmarkFile (Join-Path $OutDir ((SafeName "$($u.Name) - Firefox - $($d.Name)") + ' - bookmarks.html')) $body }
                } catch { $row.Bookmarks = -1; $row.Note += " bookmarks could not be converted: $($_.Exception.Message)" }
            }
            $row
        }
    }
}

function Request-Passwords([object[]]$Rows, [string]$SignedInUser, [string]$Dir) {
    $todo = @($Rows | Where-Object { $_.Captured -eq 'NO' -and $_.Page })
    if (-not $todo) { Good 'No browser here needs a password export.'; return }
    Say '   These browsers hold saved passwords that will be LOST in the wipe unless exported now:'
    foreach ($r in $todo) { Say ("     - {0} / {1} / {2}: {3} saved" -f $r.User, $r.Browser, $r.Profile, $(if ($r.Logins -lt 0) { 'unknown number' } else { $r.Logins })) Yellow }
    if ($Unattended) { return }
    Say '   Do this with the customer: the browser asks for their Windows PIN or password.'
    Say '   Exports are plain text. Anyone holding this drive can read them, so delete them after the restore.' Yellow
    foreach ($r in $todo) {
        if ($r.User -ne $SignedInUser) { $r.Note = "belongs to $($r.User), who is not signed in"; Warn "$($r.Browser) ($($r.Profile)): sign in to Windows as $($r.User) and run this again to export."; continue }
        Write-Host ''
        Say "   $($r.Browser), profile '$($r.Profile)'" White
        if (-not (Ask 'Export these passwords now?' $true)) { $r.Note = 'skipped by technician'; continue }
        try { Set-Clipboard $r.Page } catch { }
        Say "     1. Open $($r.Browser) and switch to profile '$($r.Profile)'"
        Say "     2. Go to $($r.Page)   (copied, just paste it in the address bar)"
        Say "     3. There, $($r.How)"
        Say "     4. Save the file into: $Dir"
        while ($true) {
            $a = Read-Host '   Press Enter once it is saved, or type S to skip'
            if ($a -match '^s') { $r.Note = 'skipped by technician'; break }
            $new = Get-ChildItem -LiteralPath $Dir -Filter *.csv | Where-Object Name -notlike 'saved - *' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if (-not $new) { Warn "No .csv file in $Dir yet."; continue }
            $csv = @(Import-Csv -LiteralPath $new.FullName -Encoding UTF8)
            if (-not $csv -or -not ($csv[0].PSObject.Properties.Name -contains 'password')) { Warn "$($new.Name) is not a password export, or it is empty."; continue }
            $name = 'saved - ' + (SafeName "$($r.User) - $($r.Browser) - $($r.Profile) ($($r.Folder))") + '.csv'
            Move-Item -LiteralPath $new.FullName -Destination (Join-Path $Dir $name) -Force
            $r.CsvRows = $csv.Count; $r.Captured = 'yes, exported'
            if ($r.Logins -gt $csv.Count) { $r.Note = "browser stores $($r.Logins) entries, export has $($csv.Count); check that nothing is missing"; Warn $r.Note }
            else { Good "$($csv.Count) passwords exported." }
            break
        }
    }
    Remove-Variable csv -ErrorAction SilentlyContinue
}
