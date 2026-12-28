<#
  update.ps1 - keeps Open Cruise Control up to date from its home on GitHub (or wherever settings.json "updates" says).
      update.ps1 -Check        is there a newer version? (asks once a day at most; -Force asks now)
      update.ps1 -Apply        download it, check every file against the download's own MANIFEST.txt, keep a copy of
                               this kit's files in _backup\, then update with the new install-occ.ps1. Your settings,
                               saved tasks, logs, Python and models are kept.
      update.ps1 -Rollback     put back the files from before the last update
      -WaitPid <id> -Restart   (used by the page) wait for the page to close first, then open it again afterwards
      -Idle                    the scheduled update (asked 2026-12-27: "make sure this thing can automatically update
                               during downtime"): only with "auto" on, nobody at the PC for idle_minutes (20), no OCC task
                               running, not on battery (unless on_battery), and a newer version out. It closes the page and
                               the tray if they're open, updates, checks the new version starts (every script parses, the
                               agent compiles), puts the old files back if not (and skips that version from then on), opens
                               again what was open, and says what happened: logs\update.log, the tray, your phone if
                               notices are set up. -IdleMinutes 0 skips the idle wait (tests).
      -Schedule / -Unschedule  add or remove the Windows scheduled task that runs -Idle every hour (Task Scheduler,
                               \OCC\, as you, no admin; it waits for a PC that was asleep or off and never wakes one).
                               install-occ.ps1 and the page's "Update by itself" switch keep it in step with "auto".
  settings.json "updates": auto (true), check (true), idle_minutes (20), on_battery (false), channel: "main" (what is
  on GitHub's main branch, the default) or "release" (the newest published GitHub release and its zip), version_url and
  zip_url (a link, or a file path for an offline update).
  Outbound HTTPS only (raw.githubusercontent.com for the version, codeload.github.com for the zip; with channel "release",
  api.github.com and the release's download). Nothing listens,
  no admin. IT can switch updates off with "updates": false in policy.json (see IT-ADMIN.txt).
#>
param([switch]$Check, [switch]$Apply, [switch]$Rollback, [switch]$Force, [int]$WaitPid = 0, [switch]$Restart,
      [switch]$Idle, [int]$IdleMinutes = -1, [switch]$Schedule, [switch]$Unschedule)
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
        idle_minutes = 20
        on_battery  = $false
        channel     = 'main'
        release_api = 'https://api.github.com/repos/q-killer/OCC/releases/latest'
    }
    $f = Join-Path $Oa 'settings.json'
    if (Test-Path $f) {
        try { $u = (Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json).updates } catch { $u = $null }
        if ($u) { foreach ($k in @($c.Keys)) { if ($u.PSObject.Properties[$k] -and $null -ne $u.$k -and "$($u.$k)" -ne '') { $c[$k] = $u.$k } } }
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

# A link, or a file on this PC or a share (an offline update from a USB stick or a folder).
function Get-Text([string]$Src) {
    if ($Src -notmatch '^https?://') { return [IO.File]::ReadAllText($Src) }
    $t = (Invoke-WebRequest $Src -UseBasicParsing -TimeoutSec 10).Content
    if ($t -is [byte[]]) { $t = [Text.Encoding]::UTF8.GetString($t) }
    [string]$t
}
# channel "release": the newest published release on GitHub, its version from the tag (v7.10.24) and its own zip
# (a zip attached to the release, else GitHub's source zip of that tag).
function Get-ReleaseInfo($cfg) {
    $r = if ($cfg.release_api -notmatch '^https?://') { [IO.File]::ReadAllText($cfg.release_api) | ConvertFrom-Json }
         else { Invoke-RestMethod $cfg.release_api -TimeoutSec 15 -Headers @{ Accept = 'application/vnd.github+json' } }
    $v = ([string]$r.tag_name).Trim() -replace '^[vV]', ''
    if ($v -notmatch '^\d+(\.\d+){0,3}$') { throw "the newest release's tag is '$($r.tag_name)', not a version number" }
    $asset = @($r.assets) | Where-Object { $_ -and $_.name -like '*.zip' } | Select-Object -First 1
    [pscustomobject]@{ version = $v; zip = $(if ($asset) { [string]$asset.browser_download_url } else { [string]$r.zipball_url }); page = [string]$r.html_url }
}

# Is there a newer version? Returns ok, local, remote, newer, checked, page (and message when it couldn't tell).
function Get-UpdateStatus([switch]$Fresh) {
    $cfg = Get-UpdateConfig; $local = Get-KitVersion
    if ($cfg.blocked) { return [pscustomobject]@{ ok = $false; disabled = $true; local = $local; message = 'Updates are switched off by your organization''s policy.' } }
    $c = Read-Cache
    if (-not $Fresh -and $c -and $c.checked -and $c.local -eq $local -and [string]$c.channel -eq [string]$cfg.channel -and ((Get-Date) - [datetime]$c.checked).TotalHours -lt 20) { return $c }
    try {
        $zip = $cfg.zip_url; $page = $cfg.page
        if ($cfg.channel -eq 'release') { $ri = Get-ReleaseInfo $cfg; $remote = $ri.version; $zip = $ri.zip; if ($ri.page) { $page = $ri.page } }
        else {
            $remote = ((Get-Text $cfg.version_url) -split "`n")[0].Trim()
            if ($remote -notmatch '^\d+(\.\d+){0,3}$') { throw "the version file says '$($remote.Substring(0, [math]::Min(40, $remote.Length)))'" }
        }
        $o = [pscustomobject]@{ ok = $true; local = $local; remote = $remote; newer = (Test-Newer $remote $local); checked = (Get-Date).ToString('o'); page = $page
                                zip = $zip; channel = [string]$cfg.channel }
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

# When a backup was made, from its name (<version>-yyyyMMdd-HHmmss): by name, 7.10.3 would sort after 7.10.24.
function Get-BackupTime($d) { if ($d.Name -match '(\d{8}-\d{6})') { $Matches[1] } else { $d.CreationTime.ToString('yyyyMMdd-HHmmss') } }

function Invoke-Update {
    $cfg = Get-UpdateConfig
    if ($cfg.blocked) { throw 'Updates are switched off by your organization''s policy.' }
    $st = Get-UpdateStatus -Fresh
    if (-not $st.ok) { throw $st.message }
    if (-not $st.newer -and -not $Force) { Write-Step "Already up to date (version $($st.local))." 'Green'; return $false }
    Write-Step "Updating Open Cruise Control from $($st.local) to $($st.remote) ..." 'Cyan'
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("occ-update-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force $tmp | Out-Null
    try {
        $zip = Join-Path $tmp 'occ.zip'
        $src = if ($st.zip) { [string]$st.zip } else { [string]$cfg.zip_url }
        Write-Step "  downloading $src"
        if ($src -notmatch '^https?://') { Copy-Item -LiteralPath $src $zip } else { Invoke-WebRequest $src -OutFile $zip -UseBasicParsing -TimeoutSec 300 }
        $head = New-Object byte[] 2; $fs = [IO.File]::OpenRead($zip); try { $null = $fs.Read($head, 0, 2) } finally { $fs.Close() }
        if ([Text.Encoding]::ASCII.GetString($head) -ne 'PK') { throw 'What came back isn''t a zip file.' }
        Write-Step "  SHA-256 $((Get-FileHash $zip -Algorithm SHA256).Hash)"
        Expand-Archive $zip -DestinationPath (Join-Path $tmp 'kit') -Force
        $new = @(Get-Item (Join-Path $tmp 'kit')) + @(Get-ChildItem (Join-Path $tmp 'kit') -Directory -Recurse -Depth 2) |   # a release zip has the kit at its top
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
        Get-ChildItem (Join-Path $Kit '_backup') -Directory -ErrorAction SilentlyContinue | Sort-Object { Get-BackupTime $_ } -Descending | Select-Object -Skip 3 |
            ForEach-Object { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }

        # Models and programs (Ollama, Node.js) are left as they are: checking them can mean gigabytes of downloads.
        # install-occ.bat updates those whenever you choose to run it.
        Write-Step '  installing with the new version''s installer (settings, tasks, logs and models are kept)'
        $shell = if ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop') { 'powershell.exe' } else { 'pwsh' }
        $ia = @('-From', $new, '-Dir', $Kit, '-NoStart', '-NoShow', '-NoShortcut', '-NoModels', '-NoPrograms')
        if ($env:OCC_UPDATE_TEST -eq '1') { $ia += '-NoEngine' }        # idle-update-test.ps1: no Python download
        & $shell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $new 'install-occ.ps1') @ia | Out-Host   # shown, not returned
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
    $b = Get-ChildItem (Join-Path $Kit '_backup') -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '*-restored' } |
         Sort-Object { Get-BackupTime $_ } -Descending | Select-Object -First 1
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

# ---- the update while nobody is using the PC (-Idle; asked 2026-12-27) --------------------------------------------
# Minutes since the last key press or mouse move in this sign-in (Windows' own count; a locked PC keeps counting).
function Get-IdleMinutes {
    if (-not ('OccIdle' -as [type])) {
        Add-Type -TypeDefinition @"
using System; using System.Runtime.InteropServices;
public static class OccIdle {
    [StructLayout(LayoutKind.Sequential)] struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO p);
    public static double Minutes() {
        LASTINPUTINFO i = new LASTINPUTINFO(); i.cbSize = (uint)Marshal.SizeOf(i);
        if (!GetLastInputInfo(ref i)) return -1;
        return unchecked((uint)Environment.TickCount - i.dwTime) / 60000.0;
    }
}
"@
    }
    [OccIdle]::Minutes()
}
# On battery now? (A desktop with no battery, or unknown, counts as plugged in.)
function Test-OnBattery {
    try { Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -eq 'Offline' } catch { $false }
}
# What of OCC is running: tasks (the agent, ask.ps1, admin mode, a terminal session), the installer or another update
# (these make it wait), and the page and the tray (closed for the update and opened again after).
function Get-OccRunning {
    $me = $PID
    $procs = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe' OR Name='python.exe' OR Name='pythonw.exe'" -ErrorAction SilentlyContinue |
               Where-Object { $_.ProcessId -ne $me -and $_.CommandLine })
    $kitRx = [regex]::Escape($Kit)
    $mine = { param($p) $p.CommandLine -match $kitRx -or $p.CommandLine -notmatch '[\\/]' }     # this kit's (or a bare name)
    [pscustomobject]@{
        Busy = @($procs | Where-Object { $_.CommandLine -match 'occ_agent\.py|\bask\.ps1|admin-task\.ps1|console\.ps1|install-occ\.ps1|update\.ps1' -and (& $mine $_) } |
                 ForEach-Object { (($_.CommandLine -split '[\\/ "]') | Where-Object { $_ -match '\.(ps1|py)$' } | Select-Object -First 1) } | Select-Object -Unique)
        Page = @($procs | Where-Object { $_.CommandLine -match 'frontdoor\.ps1' -and (& $mine $_) })
        Tray = @($procs | Where-Object { $_.CommandLine -match 'occ-tray\.ps1' -and (& $mine $_) })
    }
}
# '' = go ahead, else why not now. Pure: every input is passed in, so tests can try each case.
function Test-UpdateWindow($Cfg, [double]$IdleNow, [bool]$OnBattery, [string[]]$Busy, [int]$NeedIdle) {
    if ($Cfg.blocked) { return 'updates are switched off by policy' }
    if (-not $Cfg.auto) { return 'automatic updates are off (Settings > Updates)' }
    if ($OnBattery -and -not $Cfg.on_battery) { return 'on battery' }
    if ($IdleNow -ge 0 -and $IdleNow -lt $NeedIdle) { return "the PC is in use (last input $([math]::Round($IdleNow)) min ago; waits for $NeedIdle)" }
    if (@($Busy | Where-Object { $_ }).Count) { return "OCC is busy ($(@($Busy) -join ', '))" }
    ''
}
# Does this kit start? Every PowerShell script its MANIFEST.txt lists parses, the agent's Python compiles, VERSION
# reads as a version. '' = yes, else what is wrong (the first problem).
function Test-KitStarts([string]$Dir = $Kit) {
    $m = Join-Path $Dir 'MANIFEST.txt'
    if (-not (Test-Path $m)) { return 'MANIFEST.txt is missing' }
    if ((Get-KitVersion $Dir) -eq '0') { return 'VERSION is missing or wrong' }
    $rel = @(Get-Content $m -Encoding UTF8 | ForEach-Object { $p = $_ -split "`t"; if ($p.Count -ge 3 -and $p[0] -match '^[0-9a-f]{64}$') { $p[2] } })
    foreach ($r in $rel | Where-Object { $_ -like '*.ps1' }) {
        $f = Join-Path $Dir $r
        if (-not (Test-Path -LiteralPath $f)) { return "$r is missing" }
        $errs = $null; $null = [System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$null, [ref]$errs)
        if ($errs) { return "$r does not parse (line $($errs[0].Extent.StartLineNumber): $($errs[0].Message))" }
    }
    $py = try { Get-KitPython } catch { $null }
    $pys = @($rel | Where-Object { $_ -like 'openadapt/agent/*.py' } | ForEach-Object { Join-Path $Dir $_ })
    if ($py -and $pys) {
        $out = & $py -X utf8 -I -c "import py_compile,sys`nfor f in sys.argv[1:]: py_compile.compile(f, doraise=True)" @pys 2>&1
        if ($LASTEXITCODE -ne 0) { return "the agent's Python does not compile: $((@($out) | Select-Object -Last 1))" }
    }
    ''
}
# What happened, for the tray (a balloon, once), the page (Settings > Updates) and your phone (if notices are set up).
function Write-UpdateNotice([string]$Outcome, [string]$From, [string]$To, [string]$Message) {
    $n = [ordered]@{ when = (Get-Date).ToString('o'); outcome = $Outcome; from = $From; to = $To; message = $Message; seen = $false }
    [IO.File]::WriteAllText((Join-Path $Log 'update-notice.json'), ($n | ConvertTo-Json), $Utf8)
    Add-Content (Join-Path $Log 'update.log') "$((Get-Date).ToString('o'))  idle update: $Outcome. $Message" -Encoding UTF8
    try {
        if (Test-Path (Join-Path $Oa 'notify.urls')) {
            . (Join-Path $Oa 'notify.ps1')
            $null = Send-Notice -Title $(if ($Outcome -eq 'updated') { "OCC updated to $To" } else { 'OCC update not applied' }) -Body $Message
        }
    } catch { }
}
function Start-OccAgain($was) {
    $sh = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (@($was.Tray).Count) { Start-Process $sh -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Join-Path $Kit 'tools\occ-tray.ps1')`" -Mode run" -WindowStyle Hidden }
    if (@($was.Page).Count) { Start-Process (Join-Path $Kit 'Open-Cruise-Control.bat') -WorkingDirectory $Kit -WindowStyle Minimized }
}
$IdleState = Join-Path $Log 'update-idle.json'
function Invoke-IdleUpdate {
    $cfg = Get-UpdateConfig
    $need = if ($IdleMinutes -ge 0) { $IdleMinutes } else { [int]$cfg.idle_minutes }
    $run = Get-OccRunning
    $why = Test-UpdateWindow $cfg $(if ($need -gt 0) { Get-IdleMinutes } else { -1 }) (Test-OnBattery) $run.Busy $need
    $prev = if (Test-Path $IdleState) { try { Get-Content $IdleState -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null } }
    $skipV = if ($prev -and $prev.skip_version) { [string]$prev.skip_version } else { '' }
    $save = { param($r, $v) [IO.File]::WriteAllText($IdleState, ([ordered]@{ tried = (Get-Date).ToString('o'); result = $r; skip_version = $v } | ConvertTo-Json), $Utf8) }
    if ($why) { & $save "waiting: $why" $skipV; Write-Host "Not now: $why."; return }
    $st = Get-UpdateStatus                                 # asks the internet at most once in 20 hours
    if (-not $st.ok) { & $save "couldn't check: $($st.message)" $skipV; Write-Host $st.message; return }
    if (-not $st.newer) { & $save "up to date ($($st.local))" $skipV; Write-Host "Up to date (version $($st.local))."; return }
    if ($skipV -and $st.remote -eq $skipV) { & $save "skipping $skipV (it did not start here last time)" $skipV; Write-Host "Skipping ${skipV}: it did not start on this PC before."; return }
    $from = Get-KitVersion
    foreach ($p in @($run.Page) + @($run.Tray)) { try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop } catch { } }
    if (@($run.Page).Count + @($run.Tray).Count) { Start-Sleep -Seconds 2 }
    try { $ok = Invoke-Update }
    catch {
        $m = "The update to $($st.remote) did not finish ($($_.Exception.Message)). Still on $from."
        Write-UpdateNotice 'failed' $from $st.remote $m; & $save "failed: $($_.Exception.Message)" $skipV
        Start-OccAgain $run; return
    }
    if (-not $ok) { Start-OccAgain $run; return }
    $to = Get-KitVersion
    $bad = Test-KitStarts
    if ($bad) {
        try { Invoke-Rollback } catch { }
        $m = "Version $to did not start on this PC ($bad), so the files from $from were put back. It won't try $to again; a newer version will be tried as usual."
        Write-UpdateNotice 'rolled_back' $from $to $m; & $save "rolled back $to ($bad)" $to
        Start-OccAgain $run; return
    }
    Start-OccAgain $run
    if (@($run.Page).Count) {                              # the page was open: it has to come up again on the new version
        Start-Sleep -Seconds 25
        if (-not @((Get-OccRunning).Page).Count) {
            try { Invoke-Rollback } catch { }
            $m = "The page did not open again on version $to, so the files from $from were put back. It won't try $to again."
            Write-UpdateNotice 'rolled_back' $from $to $m; & $save "rolled back $to (the page did not start)" $to
            Start-OccAgain ([pscustomobject]@{ Page = $run.Page; Tray = @() }); return
        }
    }
    Write-UpdateNotice 'updated' $from $to "Open Cruise Control updated itself from $from to $to while the PC was idle. Your settings, tasks and models are as they were; update.ps1 -Rollback puts $from back."
    & $save "updated $from -> $to" ''
}
# The scheduled task that runs -Idle: every hour, as you, only while you're signed in; a PC that was asleep or off runs
# it when it's next on (StartWhenAvailable) and is never woken for it. One per kit folder.
function Get-UpdateTaskName { $h = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($Kit.ToLower()))).Replace('-', '').Substring(0, 8); "Update OCC when idle ($h)" }
function Set-UpdateSchedule([bool]$On) {
    if (-not ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop')) { return 'idle updates are scheduled on Windows only for now' }
    $name = Get-UpdateTaskName
    $cfg = Get-UpdateConfig
    if (-not $On -or $cfg.blocked -or -not $cfg.auto) {
        try { Unregister-ScheduledTask -TaskName $name -TaskPath '\OCC\' -Confirm:$false -ErrorAction Stop; return 'removed' } catch { return 'off' }
    }
    $sh = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $action = New-ScheduledTaskAction -Execute $sh -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Join-Path $Oa 'update.ps1')`" -Idle" -WorkingDirectory $Oa
    $start = (Get-Date).Date.AddMinutes(5)
    $trigger = New-ScheduledTaskTrigger -Daily -At $start
    $trigger.Repetition = (New-ScheduledTaskTrigger -Once -At $start -RepetitionInterval (New-TimeSpan -Hours 1) -RepetitionDuration (New-TimeSpan -Hours 23 -Minutes 55)).Repetition
    $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 1) -MultipleInstances IgnoreNew -Hidden
    Register-ScheduledTask -TaskName $name -TaskPath '\OCC\' -Action $action -Trigger $trigger -Settings $set -Description "Open Cruise Control in $Kit updates itself when the PC is idle and no task runs (update.ps1 -Idle). Turn off: Settings > Updates, or update.ps1 -Unschedule." -Force | Out-Null
    'on'
}

if ($MyInvocation.InvocationName -eq '.') { return }      # dot-sourced: just the functions
if ($WaitPid) { for ($i = 0; $i -lt 120 -and (Get-Process -Id $WaitPid -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 } }
$rc = 0
try {
    if ($Schedule -or $Unschedule) { $r = Set-UpdateSchedule ([bool]$Schedule); Write-Host "Idle updates: $r." }
    elseif ($Idle) {
        $mx = New-Object System.Threading.Mutex($false, 'Local\OCC-Update')       # one update at a time
        if (-not $mx.WaitOne(0)) { Write-Host 'Another update is running.' }
        else { try { Invoke-IdleUpdate } finally { $mx.ReleaseMutex() } }
    }
    elseif ($Rollback) { Invoke-Rollback }
    elseif ($Apply) { $null = Invoke-Update }
    else {
        $s = Get-UpdateStatus -Fresh:$Force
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
