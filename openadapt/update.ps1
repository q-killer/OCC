<#
  update.ps1 - keeps Open Cruise Control up to date from its home on GitHub (or wherever settings.json "updates" says).
      update.ps1 -Check        is there a newer version? (asks once a day at most; -Force asks now)
      update.ps1 -Apply        download it, check every file against the download's own MANIFEST.txt, keep a copy of
                               this kit's files in _backup\, then update with the new install-occ.ps1. Your settings,
                               saved tasks, logs, Python and models are kept.
      update.ps1 -Rollback     put back the files from before the last update
      -Branch <name>           update from that branch instead of the usual one (e.g. -Branch upgrade-plan to try a
                               pre-release). Add -Force to apply it even when its version isn't higher. Testing only.
      -WaitPid <id> -Restart   (used by the page) wait for the page to close first, then open it again afterwards
  Outbound HTTPS only (raw.githubusercontent.com for the version, codeload.github.com for the zip). Nothing listens,
  no admin. IT can switch updates off with "updates": false in policy.json (see IT-ADMIN.txt).
#>
param([switch]$Check, [switch]$Apply, [switch]$Rollback, [switch]$Force, [string]$Branch = '', [int]$WaitPid = 0, [switch]$Restart)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'                # Windows PowerShell's progress bar slows downloads to a crawl
$Oa = $PSScriptRoot
$Kit = Split-Path $Oa -Parent
. (Join-Path $Oa 'platform.ps1')
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
$Log = Join-Path $Oa 'logs'
New-Item -ItemType Directory -Force $Log | Out-Null
$Cache = Join-Path $Log 'update.json'
$Utf8 = New-Object Text.UTF8Encoding($false)

function Get-UpdateConfig {
    $c = [ordered]@{
        version_url = 'https://raw.githubusercontent.com/q-killer/OCC/main/VERSION'
        zip_url     = 'https://codeload.github.com/q-killer/OCC/zip/refs/heads/main'
        page        = 'https://github.com/q-killer/OCC'
        check       = $true
        auto        = $true
    }
    $f = Join-Path $Oa 'settings.json'
    if (Test-Path $f) {
        try { $u = (Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json).updates } catch { $u = $null }
        if ($u) { foreach ($k in @($c.Keys)) { if ($u.PSObject.Properties[$k] -and $null -ne $u.$k -and "$($u.$k)" -ne '') { $c[$k] = $u.$k } } }
    }
    if ($Branch -ne '') {                                  # -Branch <name>: point at that branch, keeping the same repo
        $b = $Branch.Trim()
        $c.version_url = $c.version_url -replace '/[^/]+/VERSION$', "/$b/VERSION"
        $c.zip_url     = $c.zip_url     -replace '/zip/.*$',       "/zip/refs/heads/$b"
        $c.branch      = $b
    }
    $pol = Get-KitPolicy
    if ($pol.PSObject.Properties['updates'] -and -not $pol.updates) { $c.check = $false; $c.auto = $false; $c.blocked = $true }
    [pscustomobject]$c
}
function Get-KitVersion([string]$dir = $Kit) {
    $f = Join-Path $dir 'VERSION'
    if (Test-Path $f) { $v = (Get-Content $f -TotalCount 1 -Encoding UTF8).Trim(); if ($v -match '^\d+(\.\d+){0,3}$') { return $v } }
    '0'
}
function Test-Newer([string]$remote, [string]$local) {
    $r = $remote -split '\.' | ForEach-Object { [int]$_ }; $l = $local -split '\.' | ForEach-Object { [int]$_ }
    for ($i = 0; $i -lt [math]::Max($r.Count, $l.Count); $i++) {
        $a = if ($i -lt $r.Count) { $r[$i] } else { 0 }; $b = if ($i -lt $l.Count) { $l[$i] } else { 0 }
        if ($a -ne $b) { return $a -gt $b }
    }
    $false
}
function Save-Cache($o) { [IO.File]::WriteAllText($Cache, ($o | ConvertTo-Json -Depth 4), $Utf8) }
function Read-Cache { if (Test-Path $Cache) { try { return (Get-Content $Cache -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { } }; $null }
function Write-Step([string]$t, [string]$color = 'Gray') { if ($Apply -or $Rollback) { Write-Host $t -ForegroundColor $color } }

# Is there a newer version? Returns ok, local, remote, newer, checked, page (and message when it couldn't tell).
function Get-UpdateStatus([switch]$Fresh) {
    $cfg = Get-UpdateConfig; $local = Get-KitVersion
    if ($cfg.blocked) { return [pscustomobject]@{ ok = $false; disabled = $true; local = $local; message = 'Updates are switched off by your organization''s policy.' } }
    $c = Read-Cache
    if (-not $Fresh -and $c -and $c.checked -and $c.local -eq $local -and ((Get-Date) - [datetime]$c.checked).TotalHours -lt 20) { return $c }
    try {
        $txt = (Invoke-WebRequest $cfg.version_url -UseBasicParsing -TimeoutSec 10).Content
        if ($txt -is [byte[]]) { $txt = [Text.Encoding]::UTF8.GetString($txt) }
        $remote = ([string]$txt -split "`n")[0].Trim()
        if ($remote -notmatch '^\d+(\.\d+){0,3}$') { throw "the version file says '$($remote.Substring(0, [math]::Min(40, $remote.Length)))'" }
        $o = [pscustomobject]@{ ok = $true; local = $local; remote = $remote; newer = (Test-Newer $remote $local); checked = (Get-Date).ToString('o'); page = $cfg.page }
    } catch {
        $o = [pscustomobject]@{ ok = $false; local = $local; remote = $null; newer = $false; checked = (Get-Date).ToString('o'); page = $cfg.page
                                message = "Couldn't check for updates: $($_.Exception.Message)" }
    }
    Save-Cache $o
    $o
}

# Every file the download's MANIFEST.txt lists must be there with that SHA-256 (a cut-off or altered download fails).
function Test-Download([string]$dir) {
    $m = Join-Path $dir 'MANIFEST.txt'
    if (-not (Test-Path $m)) { return 'it has no MANIFEST.txt' }
    $n = 0; $bad = @()
    foreach ($l in Get-Content $m -Encoding UTF8) {
        $p = $l -split "`t"
        if ($p.Count -lt 3 -or $p[0] -notmatch '^[0-9a-f]{64}$') { continue }
        $n++
        $f = Join-Path $dir $p[2]
        if (-not (Test-Path -LiteralPath $f)) { $bad += "missing $($p[2])"; continue }
        if ((Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLower() -ne $p[0]) { $bad += "changed $($p[2])" }
    }
    if ($n -lt 20) { return "its MANIFEST.txt lists only $n files" }
    if ($bad) { return "$($bad.Count) file(s) don't match its MANIFEST.txt: $(($bad | Select-Object -First 5) -join ', ')" }
    ''
}

function Invoke-Update {
    $cfg = Get-UpdateConfig
    if ($cfg.blocked) { throw 'Updates are switched off by your organization''s policy.' }
    $st = Get-UpdateStatus -Fresh
    if (-not $st.ok) { throw $st.message }
    if (-not $st.newer -and -not $Force) { Write-Step "Already up to date (version $($st.local))." 'Green'; return $false }
    Write-Step "Updating Open Cruise Control from $($st.local) to $($st.remote)$(if ($cfg.branch) { " (branch $($cfg.branch))" }) ..." 'Cyan'
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("occ-update-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force $tmp | Out-Null
    try {
        $zip = Join-Path $tmp 'occ.zip'
        Write-Step "  downloading $($cfg.zip_url)"
        Invoke-WebRequest $cfg.zip_url -OutFile $zip -UseBasicParsing -TimeoutSec 300
        $head = New-Object byte[] 2; $fs = [IO.File]::OpenRead($zip); try { $null = $fs.Read($head, 0, 2) } finally { $fs.Close() }
        if ([Text.Encoding]::ASCII.GetString($head) -ne 'PK') { throw 'What came back isn''t a zip file.' }
        Write-Step "  SHA-256 $((Get-FileHash $zip -Algorithm SHA256).Hash)"
        Expand-Archive $zip -DestinationPath (Join-Path $tmp 'kit') -Force
        $new = Get-ChildItem (Join-Path $tmp 'kit') -Directory -Recurse -Depth 2 |
               Where-Object { Test-Path (Join-Path $_.FullName 'openadapt/frontdoor.ps1') } | Select-Object -First 1 -ExpandProperty FullName
        if (-not $new) { throw 'The download isn''t an Open Cruise Control kit.' }
        $why = Test-Download $new
        if ($why) { throw "Not using the download: $why." }
        Write-Step '  every file matches the download''s MANIFEST.txt'
        $newVer = Get-KitVersion $new

        # A copy of this kit's own files (what its MANIFEST.txt lists; a few MB), so -Rollback can put them back.
        $bak = Join-Path $Kit ("_backup/" + (Get-KitVersion) + '-' + (Get-Date).ToString('yyyyMMdd-HHmmss'))
        $m = Join-Path $Kit 'MANIFEST.txt'
        $list = if (Test-Path $m) { @(Get-Content $m -Encoding UTF8 | ForEach-Object { $p = $_ -split "`t"; if ($p.Count -ge 3 -and $p[0] -match '^[0-9a-f]{64}$') { $p[2] } }) } else { @() }
        foreach ($rel in ($list + 'MANIFEST.txt' + 'VERSION')) {
            $f = Join-Path $Kit $rel
            if (Test-Path -LiteralPath $f) { $to = Join-Path $bak $rel; New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null; Copy-Item -LiteralPath $f $to -Force }
        }
        Write-Step "  kept a copy of the current files in $bak"
        # Only the newest three copies are kept.
        Get-ChildItem (Join-Path $Kit '_backup') -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -Skip 3 |
            ForEach-Object { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }

        # Models and programs (Ollama, Node.js) are left as they are: checking them can mean gigabytes of downloads.
        # install-occ.bat updates those whenever you choose to run it.
        Write-Step '  installing with the new version''s installer (settings, tasks, logs and models are kept)'
        $shell = if ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop') { 'powershell.exe' } else { 'pwsh' }
        & $shell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $new 'install-occ.ps1') -From $new -Dir $Kit -NoStart -NoShow -NoShortcut -NoModels -NoPrograms | Out-Host   # shown, not returned
        $code = $LASTEXITCODE
        if ($code -ne 0 -and $code -ne 2) { throw "The installer stopped (exit $code). Your copy from before is in $bak (update.ps1 -Rollback)." }
        $o = [pscustomobject]@{ ok = $true; local = (Get-KitVersion); remote = $newVer; newer = $false; checked = (Get-Date).ToString('o'); page = $cfg.page
                                updated = (Get-Date).ToString('o'); from = $st.local; backup = $bak }
        Save-Cache $o
        Add-Content (Join-Path $Log 'update.log') "$((Get-Date).ToString('o'))  updated $($st.local) -> $newVer$(if ($code -eq 2) { ' (some install steps to retry)' })" -Encoding UTF8
        Write-Step "Updated to $newVer.$(if ($code -eq 2) { ' A few install steps didn''t finish; the next update or install-occ.bat retries them.' })" 'Green'
        $true
    } finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

function Invoke-Rollback {
    $b = Get-ChildItem (Join-Path $Kit '_backup') -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
    if (-not $b) { throw 'There is no copy from before an update to put back.' }
    $n = 0
    foreach ($f in Get-ChildItem $b.FullName -Recurse -File) {
        $rel = $f.FullName.Substring($b.FullName.Length).TrimStart('\', '/')
        $to = Join-Path $Kit $rel; New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null
        Copy-Item -LiteralPath $f.FullName $to -Force; $n++
    }
    Remove-Item $Cache -Force -ErrorAction SilentlyContinue
    Add-Content (Join-Path $Log 'update.log') "$((Get-Date).ToString('o'))  rolled back to $($b.Name) ($n files)" -Encoding UTF8
    Write-Step "Put back $n files from $($b.Name). Version is now $(Get-KitVersion)." 'Green'
    # Moved aside, so a second -Rollback goes one step further back instead of repeating this one.
    Rename-Item $b.FullName ($b.Name + '-restored') -ErrorAction SilentlyContinue
}

if ($MyInvocation.InvocationName -eq '.') { return }      # dot-sourced: just the functions
if ($WaitPid) { for ($i = 0; $i -lt 120 -and (Get-Process -Id $WaitPid -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 } }
$rc = 0
try {
    if ($Rollback) { Invoke-Rollback }
    elseif ($Apply) { $null = Invoke-Update }
    else {
        $s = Get-UpdateStatus -Fresh:($Force -or $Branch -ne '')
        if ($Check -or -not $Apply) {
            if (-not $s.ok) { Write-Host $s.message -ForegroundColor Yellow; $rc = 1 }
            elseif ($s.newer) { Write-Host "Version $($s.remote) is available (this is $($s.local)). Update: tools\update.bat" -ForegroundColor Cyan }
            else { Write-Host "Up to date (version $($s.local))." -ForegroundColor Green }
        }
    }
} catch { Write-Host "Update didn't finish: $($_.Exception.Message)" -ForegroundColor Red; $rc = 1 }
if ($Restart) {
    $bat = if ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop') { Join-Path $Kit 'Open-Cruise-Control.bat' } else { Join-Path $Kit 'Open-Cruise-Control.sh' }
    Write-Host 'Opening Open Cruise Control again ...' -ForegroundColor Cyan
    if ($bat -like '*.bat') { Start-Process $bat -WorkingDirectory $Kit -WindowStyle Minimized } else { Start-Process 'sh' -ArgumentList "`"$bat`"" }
    Start-Sleep -Seconds 3
}
exit $rc
