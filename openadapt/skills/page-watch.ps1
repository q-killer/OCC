<#
  page-watch.ps1 - tell me when a web page changes (a vendor status page, a bid board, a policy page). Read-only.
    page-watch.ps1 -Url https://status.vendor.com
    page-watch.ps1 -Url https://portal.example.com/notices -Contains "outage"     only care whether this text is there
  The first check saves what the page says; later checks compare against it and send a notice when it changes.
  Lines that change on every visit (clocks, "5 minutes ago") are ignored so you don't get noise.

  Reading and comparing pages is done by changedetection.io (Apache-2.0) when it is installed
  (tools/changedetection/setup-changedetection.ps1): better text extraction, PDFs and JSON, and it refuses
  addresses inside private networks unless settings.json allows them. It runs in batch mode - check, save,
  exit - so its web server never starts. Without it, a simple built-in check is used.
  Pages behind a sign-in can't be read this way - record a task that opens and reads them instead.
#>
param([Parameter(Mandatory)][string]$Url, [string]$Contains = '',
      [switch]$BuiltIn,                                  # use the simple built-in check even if changedetection.io is there
      [switch]$AllowPrivate,                             # this run only: same as settings.json page_watch.allow_private_addresses
      [string]$StateDir = '', [string[]]$NotifyTo)       # for tests: where to keep state, where notices go
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$Kit = Split-Path $Root -Parent
. (Join-Path $Root 'notify.ps1')
. (Join-Path $Root 'watch-sources.ps1')                          # ConvertTo-PlainText
. (Join-Path $Root 'platform.ps1')                               # Get-KitPython
if (-not $StateDir) { $StateDir = Join-Path $Root 'logs' }
function Send-PageNotice([string]$Body) { if ($NotifyTo) { $null = Send-Notice -Title 'Page changed' -Body $Body -Targets $NotifyTo } else { $null = Send-Notice -Title 'Page changed' -Body $Body } }
$Url = $Url.Trim().TrimEnd('.', ',', ';', ')')
if ($Url -notmatch '^https?://') { $Url = "https://$Url" }

# Lines that change on every visit. Same rules for both engines (changedetection.io takes them as /regex/ ignore rules).
$volatileRules = @('\b\d{1,2}:\d{2}(:\d{2})?\s*(am|pm)?\b', '\b(seconds?|minutes?|hours?|days?)\s+ago\b', '\bupdated\b.*\d', '^\W*\d+\W*$')
$volatile = '(?i)' + (($volatileRules | ForEach-Object { "($_)" }) -join '|')
function Get-CleanLines([string]$Text) {
    @($Text -split "\r?\n" | ForEach-Object { ($_ -replace '\s+', ' ').Trim() } | Where-Object { $_ -and $_ -notmatch $volatile })
}

# ---- report: same wording whichever engine read the page -------------------------------------------------
function Show-Result([bool]$First, [string[]]$Old, [string[]]$New) {
    $Old = @($Old | Where-Object { $_ }); $New = @($New | Where-Object { $_ })
    if ($Contains) {
        $has = { param($l) [bool](($l -join "`n") -match [regex]::Escape($Contains)) }
        $now = & $has $New
        Write-Host "'$Contains' is $(if ($now) { 'ON' } else { 'not on' }) $Url"
        if ($First) { Write-Host 'First check: saved. Future checks tell you when that changes.'; return }
        if ($now -ne (& $has $Old)) {
            $msg = if ($now) { "'$Contains' has appeared on $Url" } else { "'$Contains' is no longer on $Url" }
            Write-Host $msg -ForegroundColor Yellow
            Send-PageNotice $msg
        } else { Write-Host 'No change since last check.' }
        return
    }
    if ($First) { Write-Host "First check of $Url : saved $($New.Count) lines. Future checks tell you what changed."; return }
    if ($Old.Count -and $New.Count) {
        $diff = @(Compare-Object $Old $New -CaseSensitive)
        $added = @($diff | Where-Object SideIndicator -eq '=>' | ForEach-Object InputObject)
        $removed = @($diff | Where-Object SideIndicator -eq '<=' | ForEach-Object InputObject)
    } else { $added = $New; $removed = $Old }                  # Compare-Object refuses an empty side
    if (-not ($added.Count + $removed.Count)) { Write-Host "No change on $Url since last check."; return }
    Write-Host "$Url changed: $($added.Count) line(s) new, $($removed.Count) gone." -ForegroundColor Yellow
    $added | Select-Object -First 10 | ForEach-Object { Write-Host "  + $_" -ForegroundColor Green }
    $removed | Select-Object -First 10 | ForEach-Object { Write-Host "  - $_" -ForegroundColor DarkGray }
    $sample = (@($added | Select-Object -First 3 | ForEach-Object { "+ $(if ($_.Length -gt 120) { $_.Substring(0, 120) + '...' } else { $_ })" })) -join "`n"
    Send-PageNotice "$Url`n$($added.Count) new line(s), $($removed.Count) gone`n$sample"
}

# ---- engine 1: changedetection.io, batch mode ---------------------------------------------------------------
$cdHome = Join-Path $Kit 'tools/changedetection'
$cdLib = Join-Path $cdHome 'site-packages'
$py = Get-KitPython
if (-not $BuiltIn -and $py -and (Test-Path (Join-Path $cdLib 'changedetectionio'))) {
    $ds = Join-Path $StateDir 'changedetection'
    New-Item -ItemType Directory -Force $ds | Out-Null
    $title = "OCC: $Url" + $(if ($Contains) { " | contains: $Contains" } else { '' })   # one watch per page + phrase
    function Find-Watch {
        foreach ($f in Get-ChildItem $ds -Directory -ErrorAction SilentlyContinue) {
            $wf = Join-Path $f.FullName 'watch.json'
            if (-not (Test-Path $wf)) { continue }
            $w = Get-Content $wf -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($w.url -eq $Url -and $w.title -eq $title) { return [pscustomobject]@{ Uuid = $f.Name; Dir = $f.FullName; Watch = $w } }
        }
    }
    function Get-Snapshots($W) {
        $h = Join-Path $W.Dir 'history.txt'
        if (-not (Test-Path $h)) { return @() }
        @(Get-Content $h -Encoding UTF8 | Where-Object { $_ -match '^\d+,' } | ForEach-Object {
            $t, $f = $_ -split ',', 2; [pscustomobject]@{ Time = [long]$t; File = Join-Path $W.Dir $f.Trim() } } | Sort-Object Time)
    }
    function Read-Snapshot([string]$File) {
        if (-not (Test-Path $File) -and (Test-Path "$File.br")) { $File = "$File.br" }
        if ($File -notmatch '\.br$') { return [IO.File]::ReadAllText($File, [Text.Encoding]::UTF8) }
        # Compressed snapshot (from a run made without the setting below): brotli comes with changedetection.io.
        $code = "import sys; sys.path.insert(0, sys.argv[1]); import brotli; sys.stdout.buffer.write(brotli.decompress(open(sys.argv[2],'rb').read()))"
        $tmp = [IO.Path]::GetTempFileName()
        try { & $py -I -c $code $cdLib $File > $tmp; [IO.File]::ReadAllText($tmp, [Text.Encoding]::UTF8) } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
    }

    $w = Find-Watch
    $before = if ($w) { @(Get-Snapshots $w).Count } else { 0 }
    $optFile = $null
    $cdArgs = @('-I', (Join-Path $cdHome 'cd_run.py'), $cdLib, '-d', $ds, '-h', '127.0.0.1', '-p', '0', '-b', '-l', 'WARNING')
    if ($w) { $cdArgs += '-r', $w.Uuid }
    else {
        $opts = [ordered]@{ title = $title; ignore_text = @($volatileRules | ForEach-Object { "/$_/i" }) }
        $optFile = Join-Path $ds 'new-watch.json'                        # cd_run.py reads @file: no JSON on the command line
        [IO.File]::WriteAllText($optFile, ($opts | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding($false)))
        $cdArgs += '-u', $Url, '-u0', "@$optFile"
    }

    $settings = try { Get-Content (Join-Path $Root 'settings.json') -Raw | ConvertFrom-Json } catch { $null }
    $allowPrivate = $AllowPrivate -or [bool]($settings -and $settings.page_watch -and $settings.page_watch.allow_private_addresses)
    $saved = @{ T = $env:SNAPSHOT_BROTLI_COMPRESSION_THRESHOLD; P = $env:ALLOW_IANA_RESTRICTED_ADDRESSES }
    $env:SNAPSHOT_BROTLI_COMPRESSION_THRESHOLD = '1000000000'        # keep snapshots as plain text, readable from here
    $env:ALLOW_IANA_RESTRICTED_ADDRESSES = $(if ($allowPrivate) { 'true' } else { 'false' })
    $log = Join-Path $ds 'last-run.log'
    try {
        & { $ErrorActionPreference = 'Continue'; & $py @cdArgs 2>&1 | ForEach-Object { "$_" } } | Out-File $log -Encoding UTF8
        $rc = $LASTEXITCODE
    } finally {
        $env:SNAPSHOT_BROTLI_COMPRESSION_THRESHOLD = $saved.T; $env:ALLOW_IANA_RESTRICTED_ADDRESSES = $saved.P
        if ($optFile) { Remove-Item -LiteralPath $optFile -ErrorAction SilentlyContinue }
    }

    $w = Find-Watch
    if ($rc -ne 0 -or -not $w) {
        $why = @(Get-Content $log -ErrorAction SilentlyContinue | Where-Object { $_ -match 'CRITICAL|ERROR|Exception' } | Select-Object -Last 3) -join ' / '
        throw "changedetection.io couldn't run (exit $rc). $why  Details: $log"
    }
    $err = $w.Watch.last_error
    if ($err -and $err -ne $false) {
        if ("$err" -match 'private/reserved') {
            throw "$Url is inside a private network (an intranet or local address). Those are refused unless you allow them: in openadapt\settings.json set `"page_watch`": { `"allow_private_addresses`": true }."
        }
        throw "Couldn't read $Url : $err"
    }
    $snaps = @(Get-Snapshots $w)
    if ($snaps.Count -eq 0) { throw "changedetection.io read $Url but saved nothing (an empty page?). Details: $log" }
    $new = @(Get-CleanLines (Read-Snapshot $snaps[-1].File))
    if ($before -eq 0) { Show-Result $true @() $new; return }                # this watch's first check
    if ($snaps.Count -eq $before) { Show-Result $false $new $new; return }   # no new snapshot: nothing changed (beyond ignored lines)
    Show-Result $false @(Get-CleanLines (Read-Snapshot $snaps[-2].File)) $new
    return
}

# ---- engine 2: simple built-in check (until changedetection.io is installed) -------------------------------
if (-not $BuiltIn) { Write-Host 'Using the simple built-in check. For better results: tools\changedetection\setup-changedetection.ps1' -ForegroundColor DarkGray }
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
$resp = Invoke-WebRequest $Url -UseBasicParsing -TimeoutSec 30
$html = if ($resp.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($resp.Content) } else { [string]$resp.Content }
$lines = @(Get-CleanLines (ConvertTo-PlainText $html))
$dir = Join-Path $StateDir 'page-watch'; New-Item -ItemType Directory -Force $dir | Out-Null
$key = -join ([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($Url + '|' + $Contains)) | Select-Object -First 6 | ForEach-Object { $_.ToString('x2') })
$state = Join-Path $dir "$key.txt"
$first = -not (Test-Path $state)
$old = if (-not $first) { @(Get-Content $state -Encoding UTF8 | Select-Object -Skip 1) } else { @() }
[IO.File]::WriteAllLines($state, [string[]](@("# $Url") + $lines), (New-Object Text.UTF8Encoding($false)))
Show-Result $first $old $lines
