# Run: powershell -ExecutionPolicy Bypass -File tools\occ-test\install-race-test.ps1 -From <kit zip>   (results in Documents\occ-tests)
# install-race-test.ps1 - the installer and Open Cruise Control's page at the same time. Written by Claude.
#   1. installs a fresh kit from the zip (no programs, no models, no start) and checks it leaves installing.json "finished"
#   2. plays an installer that is still downloading (a live process + installing.json saying "Models 42%")
#   3. starts the kit's page against a stand-in Telegram (127.0.0.1 only) and checks, through its own API:
#      it reports the install, refuses its own "install it" buttons and updates, and connects Telegram meanwhile
#   4. ends the "installer" and checks the page sees it finished. Leaves the page up 3 minutes in each state to look at.
param([string]$Out = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'occ-tests'), [Parameter(Mandatory)][string]$From,
      [int]$TgPort = 18767, [int]$LookSeconds = 180)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Out | Out-Null
$root = Join-Path $Out "race-$(Get-Date -Format 'yyyyMMdd-HHmm')"; New-Item -ItemType Directory -Force $root | Out-Null
$res = Join-Path $Out 'install-race-test-result.txt'
function Say($m) { $l = "$(Get-Date -Format 'HH:mm:ss') $m"; Add-Content $res $l; Write-Host $l }
$script:fails = 0
function Check([string]$name, [bool]$ok, [string]$got = '') { Say "$(if ($ok) { 'ok  ' } else { 'FAIL' }) $name$(if ($got) { ": $got" })"; if (-not $ok) { $script:fails++ } }
Set-Content $res "install race test, folder $root"
$procs = @()
try {
    $unz = Join-Path $root 'unz'; Expand-Archive $From $unz
    $inst = Get-ChildItem $unz -Recurse -Filter install-occ.ps1 | Select-Object -First 1
    $kit = Join-Path $root 'OCC'
    Say 'installing (no programs, models, shortcut, start or slideshow) ...'
    $p = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$($inst.FullName)`"", '-Dir', "`"$kit`"", '-NoModels', '-NoPrograms', '-NoEngine', '-NoShortcut', '-NoStart', '-NoShow' `
        -RedirectStandardOutput (Join-Path $root 'install-console.txt') -RedirectStandardError (Join-Path $root 'install-err.txt') -PassThru -WindowStyle Hidden
    $null = $p.Handle                                 # without this, PowerShell loses the exit code
    if (-not $p.WaitForExit(600000)) { throw 'install timeout' }
    Check 'installer ran' ($p.ExitCode -in 0, 2) "exit $($p.ExitCode)"
    $isf = Join-Path $kit 'openadapt\logs\installing.json'
    $st = if (Test-Path $isf) { Get-Content $isf -Raw | ConvertFrom-Json } else { $null }
    Check 'installer left installing.json, finished' ([bool]($st -and $st.finished -and $st.pid)) $(if ($st) { "finished=$($st.finished) pid=$($st.pid) stages=$(@($st.stages).Count)" } else { 'missing' })
    Check 'VERSION' ([bool](Get-Content (Join-Path $kit 'VERSION') -ErrorAction SilentlyContinue)) "$(Get-Content (Join-Path $kit 'VERSION') -ErrorAction SilentlyContinue)"

    # an installer still at work
    $fake = Start-Process powershell -ArgumentList '-NoProfile', '-Command', 'Start-Sleep 1800' -PassThru -WindowStyle Hidden; $procs += $fake
    $busy = [ordered]@{ t = 1; pid = $fake.Id; finished = $false; failed = ''; detail = 'qwen3-vl:8b: 2.6 of 6.1 GB'
        stages = @([ordered]@{ id = 'kit'; title = 'The kit'; state = 'ok' }, [ordered]@{ id = 'python'; title = 'Python'; state = 'ok' },
                   [ordered]@{ id = 'models'; title = 'Models (3 of 3)'; state = 'run'; pct = 42 }, [ordered]@{ id = 'icons'; title = 'Icons'; state = '' }) }
    [IO.File]::WriteAllText($isf, ($busy | ConvertTo-Json -Depth 5 -Compress), (New-Object Text.UTF8Encoding($false)))

    $py = 'Q:\OCC\openadapt\python\python.exe'
    $tgs = Join-Path $root 'tg'; New-Item -ItemType Directory -Force $tgs | Out-Null
    $mp = Start-Process $py -ArgumentList "`"$(Join-Path $PSScriptRoot 'mock_telegram.py')`"", "$TgPort", "`"$tgs`"" -PassThru -WindowStyle Hidden; $procs += $mp
    $env:OCC_TELEGRAM_API = "http://127.0.0.1:$TgPort"
    $fo = Join-Path $root 'frontdoor-out.txt'
    $door = Join-Path $kit 'openadapt\frontdoor.ps1'
    $fp = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$door`"", '-NoBrowser', '-IdleMinutes', '20' `
        -RedirectStandardOutput $fo -RedirectStandardError (Join-Path $root 'frontdoor-err.txt') -PassThru -WindowStyle Hidden; $procs += $fp
    $url = $null
    for ($i = 0; $i -lt 120 -and -not $url; $i++) { Start-Sleep 1; if (Test-Path $fo) { $url = (Select-String -Path $fo -Pattern 'http://127\.0\.0\.1:\d+/\?t=\S+' | Select-Object -First 1).Matches.Value } }
    if (-not $url) { Get-Content (Join-Path $root 'frontdoor-err.txt') -ErrorAction SilentlyContinue | ForEach-Object { Add-Content $res "    $_" }; throw 'page did not start' }
    Set-Content (Join-Path $Out 'race-url.txt') $url
    Say "page: $url"
    $base = $url -replace '/\?t=.*$', ''; $tok = $url -replace '^.*[?&]t=', ''
    $H = @{ 'x-kit-token' = $tok }
    function Api([string]$path, $body) {
        if ($null -eq $body) { Invoke-RestMethod "$base$path" -Headers $H -TimeoutSec 60 }
        else { Invoke-RestMethod "$base$path" -Method Post -Headers $H -ContentType 'application/json' -Body ($body | ConvertTo-Json -Compress) -TimeoutSec 60 }
    }

    $w = Api '/api/setup' $null
    Check 'page sees the installer' ([bool]$w.installing) "$($w.installing | ConvertTo-Json -Compress)"
    Check 'step and percent' ($w.installing.step -eq 'Models (3 of 3)' -and $w.installing.pct -eq 42)
    $r = Api '/api/setup/run' @{ id = 'engine' }
    Check 'its own Install-it button waits for the installer' (-not $r.ok -and $r.message -match 'installer') $r.message
    $r = Api '/api/update/apply' @{}
    Check 'no update while installing' (-not $r.ok) $r.message
    $s = Api '/api/status' $null
    Check 'did not start an Ollama of its own' (-not $s.startedOllama)
    $me = [regex]::Escape($door)
    $open = [bool]@(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" | Where-Object { $_.CommandLine -match $me }).Count
    Check "installer's one-copy check finds the open page" $open

    # Telegram while it "downloads"
    $r = Api '/api/telegram/start' @{ token = 'Here is your token: 123456789:AAH4kTESTtokenTESTtokenTESTtokenXYZ Keep it safe' }
    Check 'Telegram start mid-install' ([bool]$r.ok) "bot $($r.bot) code $($r.code)"
    if ($r.ok) {
        Start-Sleep 3; [IO.File]::WriteAllText((Join-Path $tgs 'tap.txt'), "/start $($r.code)")
        $done = $null
        for ($i = 0; $i -lt 20 -and -not $done; $i++) { Start-Sleep 2; $c = Api '/api/telegram/check' @{}; if ($c.done) { $done = $c } }
        Check 'Telegram connected mid-install' ([bool]$done) "$($done.message)"
    }
    $w = Api '/api/setup' $null
    Check 'notices step done' ([bool](@($w.steps | Where-Object { $_.id -eq 'notify' -and $_.ok }).Count)) ''
    Say "looking time: installer 'running' for $LookSeconds s (open $url)"
    Start-Sleep $LookSeconds

    Stop-Process -Id $fake.Id -Force
    Start-Sleep 2
    $w = Api '/api/setup' $null
    Check 'page sees the installer gone' (-not $w.installing)
    $busy.finished = $true; $busy.pid = $PID
    [IO.File]::WriteAllText($isf, ($busy | ConvertTo-Json -Depth 5 -Compress), (New-Object Text.UTF8Encoding($false)))
    $w = Api '/api/setup' $null
    Check 'finished flag honoured' (-not $w.installing)
    $r = Api '/api/setup/run' @{ id = 'nothing-such' }
    Check 'setup buttons back (unknown id answered normally)' ($r.message -eq 'Unknown setup step.') $r.message
    Say "looking time: finished for $LookSeconds s"
    Start-Sleep $LookSeconds
} catch { Say "ERROR: $($_.Exception.Message)"; $script:fails++ }
finally {
    foreach ($p in $procs) { try { if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force } } catch { } }
    Say $(if ($script:fails) { "$($script:fails) FAILED" } else { 'ALL OK' })
    Say 'stopped everything it started. DONE'
}
