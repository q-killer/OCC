# Run: powershell -ExecutionPolicy Bypass -File tools\occ-test\fresh-install-test.ps1 [-From <zip file or link>]   (results in Documents\occ-tests)
# fresh-install-test.ps1 - installs a fresh OCC from GitHub into a test folder, starts its page against a stand-in Telegram
# (127.0.0.1 only) and plays the phone: when the page shows a code, it "taps Start". Written by Claude.
# Leaves the page running 25 minutes so Settings and the setup bar can be clicked through, then stops everything it started.
param([string]$Out = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'occ-tests'), [string]$From = 'https://codeload.github.com/q-killer/OCC/zip/refs/heads/main', [int]$TgPort = 18766)
$ErrorActionPreference = 'Stop'
$Base = $Out; New-Item -ItemType Directory -Force $Base | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmm'
$root = Join-Path $Base "fresh-$stamp"; New-Item -ItemType Directory -Force $root | Out-Null
$out = Join-Path $Base 'fresh-install-test-result.txt'
function Say($m) { $l = "$(Get-Date -Format 'HH:mm:ss') $m"; Add-Content $out $l; Write-Host $l }
Set-Content $out "fresh install test, folder $root"
$procs = @()
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $ProgressPreference = 'SilentlyContinue'
    Say 'downloading the kit from GitHub (main) ...'
    $zip = Join-Path $root 'occ-main.zip'
    if ($From -notmatch '^https?://') { Copy-Item $From $zip } else { Invoke-WebRequest $From -OutFile $zip -UseBasicParsing }   # (PowerShell names ignore case: not $Zip)
    Say "zip $([math]::Round((Get-Item $zip).Length/1KB)) KB"
    $kit = Join-Path $root 'OCC'
    Say 'running install-occ.ps1 (no models, no Ollama/Node download, no shortcut, no start) ...'
    $ilog = Join-Path $root 'install-console.txt'
    $unz = Join-Path $root 'unz'; Expand-Archive $zip $unz
    $inst = Get-ChildItem $unz -Recurse -Filter install-occ.ps1 | Select-Object -First 1
    $p = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$($inst.FullName)`"", '-Dir', "`"$kit`"", '-NoModels', '-NoPrograms', '-NoShortcut', '-NoStart', '-NoShow' `
        -RedirectStandardOutput $ilog -RedirectStandardError (Join-Path $root 'install-err.txt') -PassThru -WindowStyle Hidden
    if (-not $p.WaitForExit(900000)) { Say 'install still running after 15 minutes'; throw 'install timeout' }
    Say "install exit $($p.ExitCode); last lines:"
    Get-Content $ilog -Tail 25 | ForEach-Object { Add-Content $out "    $_" }
    Say "VERSION: $(Get-Content (Join-Path $kit 'VERSION') -ErrorAction SilentlyContinue)"
    $vk = Join-Path $kit 'tools\manifest.ps1'                  # what tools\verify-kit.bat runs: every file against MANIFEST.txt
    if (Test-Path $vk) { $v = & powershell -NoProfile -ExecutionPolicy Bypass -File $vk -Verify 2>&1 | Select-Object -Last 4; $v | ForEach-Object { Add-Content $out "    verify: $_" } }
    else { Say 'verify: tools\manifest.ps1 missing from the install' }
    Say "python engine: $(Test-Path (Join-Path $kit 'openadapt\python\python.exe'))"

    # stand-in Telegram
    $py = Join-Path $kit 'openadapt\python\python.exe'; if (-not (Test-Path $py)) { $py = 'Q:\OCC\openadapt\python\python.exe' }
    $tgs = Join-Path $root 'tg'; New-Item -ItemType Directory -Force $tgs | Out-Null
    $mp = Start-Process $py -ArgumentList "`"$(Join-Path $PSScriptRoot 'mock_telegram.py')`"", "$TgPort", "`"$tgs`"" -PassThru -WindowStyle Hidden
    $procs += $mp; Start-Sleep 2
    Say "stand-in Telegram on 127.0.0.1:$TgPort (pid $($mp.Id))"

    # the fresh kit's page, pointed at the stand-in
    $env:OCC_TELEGRAM_API = "http://127.0.0.1:$TgPort"
    $fo = Join-Path $root 'frontdoor-out.txt'
    $fp = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $kit 'openadapt\frontdoor.ps1')`"", '-NoBrowser', '-IdleMinutes', '30' `
        -RedirectStandardOutput $fo -RedirectStandardError (Join-Path $root 'frontdoor-err.txt') -PassThru -WindowStyle Hidden
    $procs += $fp
    $url = $null
    for ($i = 0; $i -lt 120 -and -not $url; $i++) { Start-Sleep 1; if (Test-Path $fo) { $url = (Select-String -Path $fo -Pattern 'http://127\.0\.0\.1:\d+/\?t=\S+' | Select-Object -First 1).Matches.Value } }
    if (-not $url) { Say 'page did not start'; Get-Content $fo, (Join-Path $root 'frontdoor-err.txt') -ErrorAction SilentlyContinue | ForEach-Object { Add-Content $out "    $_" }; throw 'no page' }
    Set-Content (Join-Path $Base 'fresh-url.txt') $url
    Say "page: $url"

    # the phone: when a code shows up, tap Start after a few seconds
    $away = Join-Path $kit 'openadapt\logs\away'
    $end = (Get-Date).AddMinutes(25); $tapped = @{}
    while ((Get-Date) -lt $end -and -not $fp.HasExited) {
        Start-Sleep 2
        $cf = Join-Path $away 'tg-connect.json'
        if (Test-Path $cf) {
            $c = Get-Content $cf -Raw | ConvertFrom-Json
            if (-not $tapped[$c.code]) {
                Say "page asked to connect: bot @$($c.bot), code $($c.code); tapping Start in 6 s"
                Start-Sleep 6; [IO.File]::WriteAllText((Join-Path $tgs 'tap.txt'), "/start $($c.code)"); $tapped[$c.code] = 1
            }
        }
        $tf = Join-Path $away 'tg.json'
        if ((Test-Path $tf) -and -not $script:paired) {
            $t = Get-Content $tf -Raw | ConvertFrom-Json
            if ($t.user_id) {
                $script:paired = $true
                Say "PAIRED: tg.json user_id=$($t.user_id) username=$($t.username) offset=$($t.offset)"
                $nu = Join-Path $kit 'openadapt\notify.urls'
                Say "notify.urls telegram line: $(if (Test-Path $nu) { ((Get-Content $nu | Where-Object { $_ -match '^tgram://' }) -replace '//(\d+):[^/]+/', '//$1:<token>/') } else { 'MISSING' })"
                Say "hello sent: $(if (Test-Path (Join-Path $tgs 'sent.jsonl')) { (Get-Content (Join-Path $tgs 'sent.jsonl') | Select-Object -Last 1) } else { 'none' })"
            }
        }
    }
    Say 'Telegram calls the page made:'
    if (Test-Path (Join-Path $tgs 'calls.jsonl')) { Get-Content (Join-Path $tgs 'calls.jsonl') | ForEach-Object { Add-Content $out "    $_" } }
} catch { Say "ERROR: $($_.Exception.Message)" }
finally {
    foreach ($p in $procs) { try { if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force } } catch { } }
    Say 'stopped the page and the stand-in. DONE'
}
