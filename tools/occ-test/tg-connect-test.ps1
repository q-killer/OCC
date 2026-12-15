# Run: powershell -ExecutionPolicy Bypass -File tools\occ-test\tg-connect-test.ps1 -Kit <a COPY of the kit>   (results in Documents\occ-tests)
# tg-connect-test.ps1 - connecting Telegram from the page, and the bot answering while away mode is off. Written by Claude.
# Uses a stand-in Telegram on 127.0.0.1 (mock_telegram.py) and the kit copy's own page helper; never the real bot.
#   1. the code is 6 digits; any message to the bot shows "Is this you?" and Connect pairs that person
#   2. Connect for someone who didn't write is refused; 5 wrong codes cancel the code; the code itself still works
#   3. the tray's doorman (tg-doorman.ps1) answers the owner (/status, /help), ignores strangers, and stays quiet while
#      the page is connecting a phone
param([Parameter(Mandatory)][string]$Kit, [string]$Out = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'occ-tests'),
      [string]$Py = 'Q:\OCC\openadapt\python\python.exe', [int]$TgPort = 18771)
$ErrorActionPreference = 'Stop'
if ((Resolve-Path $Kit).Path.TrimEnd('\') -eq 'Q:\OCC') { throw 'Give it a COPY of the kit: the test pairs a fake bot and would replace your Telegram settings.' }
New-Item -ItemType Directory -Force $Out | Out-Null
$root = Join-Path $Out "tgc-$(Get-Date -Format 'yyyyMMdd-HHmmss')"; New-Item -ItemType Directory -Force $root | Out-Null
$res = Join-Path $Out 'tg-connect-test-result.txt'
function Say($m) { $l = "$(Get-Date -Format 'HH:mm:ss') $m"; Add-Content $res $l; Write-Host $l }
$script:fails = 0
function Check([string]$name, [bool]$ok, [string]$got = '') { Say "$(if ($ok) { 'ok  ' } else { 'FAIL' }) $name$(if ($got) { ": $got" })"; if (-not $ok) { $script:fails++ } }
Set-Content $res "Telegram connect test, kit $Kit, folder $root"
$procs = @()
$TOKEN = '123456789:AAH4kTESTtokenTESTtokenTESTtokenXYZ'
try {
    $oa = Join-Path $Kit 'openadapt'
    Remove-Item (Join-Path $oa 'notify.urls') -Force -ErrorAction SilentlyContinue
    $away = Join-Path $root 'away'; New-Item -ItemType Directory -Force $away | Out-Null
    $tgs = Join-Path $root 'tg'; New-Item -ItemType Directory -Force $tgs | Out-Null
    $tap = Join-Path $tgs 'tap.txt'
    function Tap([string[]]$lines) { [IO.File]::WriteAllText($tap, ($lines -join "`n"), (New-Object Text.UTF8Encoding($false))) }
    function Sent { if (Test-Path (Join-Path $tgs 'sent.jsonl')) { @(Get-Content (Join-Path $tgs 'sent.jsonl') -Encoding UTF8 | ForEach-Object { $_ | ConvertFrom-Json }) } else { @() } }
    $mp = Start-Process $Py -ArgumentList "`"$(Join-Path $PSScriptRoot 'mock_telegram.py')`"", "$TgPort", "`"$tgs`"" -PassThru -WindowStyle Hidden; $procs += $mp
    $env:OCC_TELEGRAM_API = "http://127.0.0.1:$TgPort"; $env:OCC_AWAY_DIR = $away
    $fo = Join-Path $root 'frontdoor-out.txt'
    $fp = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $oa 'frontdoor.ps1')`"", '-NoBrowser', '-IdleMinutes', '10' `
        -RedirectStandardOutput $fo -RedirectStandardError (Join-Path $root 'frontdoor-err.txt') -PassThru -WindowStyle Hidden; $procs += $fp
    $url = $null
    for ($i = 0; $i -lt 90 -and -not $url; $i++) { Start-Sleep 1; if (Test-Path $fo) { $url = (Select-String -Path $fo -Pattern 'http://127\.0\.0\.1:\d+/\?t=\S+' | Select-Object -First 1).Matches.Value } }
    if (-not $url) { Get-Content (Join-Path $root 'frontdoor-err.txt') -ErrorAction SilentlyContinue | ForEach-Object { Add-Content $res "    $_" }; throw 'page did not start' }
    Say "page: $url"
    $base = $url -replace '/\?t=.*$', ''; $H = @{ 'x-kit-token' = ($url -replace '^.*[?&]t=', '') }
    function Api([string]$path, $body) { Invoke-RestMethod "$base$path" -Method Post -Headers $H -ContentType 'application/json' -Body ($body | ConvertTo-Json -Compress) -TimeoutSec 60 }

    # 1. any message, then Connect
    $r = Api '/api/telegram/start' @{ token = "Use this token: $TOKEN" }
    Check 'start' ([bool]$r.ok) "bot $($r.bot)"
    Check 'code is 6 digits' ([string]$r.code -match '^\d{6}$') $r.code
    $c = Api '/api/telegram/check' @{}
    Check 'waiting, nobody yet' ($c.ok -and -not $c.done -and -not $c.seen) $c.message
    Tap @('1001 jon hello', '1002 eve hi there')
    $c = Api '/api/telegram/check' @{}
    $names = @($c.who | ForEach-Object { $_.username }) -join ','
    Check 'shows who wrote (both)' ($c.ok -and -not $c.done -and $names -match 'jon_test' -and $names -match 'eve') $names
    Check 'no message text or chat sent to the page' (-not ($c.who | Where-Object { $_.PSObject.Properties.Name -contains 'msg' })) ''
    $k = Api '/api/telegram/confirm' @{ id = '424242' }
    Check 'Connect for someone who did not write is refused' (-not $k.ok -and -not $k.done) $k.message
    $jon = @($c.who | Where-Object { $_.username -eq 'jon_test' })[0]
    $k = Api '/api/telegram/confirm' @{ id = $jon.id }
    Check 'Connect pairs' ([bool]$k.done) $k.message
    $nu = Get-Content (Join-Path $oa 'notify.urls') -Raw -ErrorAction SilentlyContinue
    Check 'notify.urls has the bot and Jon''s chat' ($nu -match [regex]::Escape("tgram://$TOKEN/555000111")) ''
    $tg = Get-Content (Join-Path $away 'tg.json') -Raw | ConvertFrom-Json
    Check 'paired to Jon, messages marked read' ($tg.user_id -eq 555000111 -and $tg.offset -eq 1003) "user $($tg.user_id) offset $($tg.offset)"
    Check 'hello sent to Jon' ([bool](Sent | Where-Object { $_.chat_id -eq 555000111 -and $_.text -match '^Connected to Open Cruise Control' })) ''
    Check 'connect files cleaned up' (-not (Test-Path (Join-Path $away 'tg-connect.json')) -and -not (Test-Path (Join-Path $away 'pair.json'))) ''

    # 2. wrong codes, then the right code
    $r = Api '/api/telegram/start' @{}
    Check 'pair again with the saved bot' ([bool]$r.ok -and $r.code -match '^\d{6}$') $r.code
    $wrong = @(1..5 | ForEach-Object { $x = '{0:D6}' -f ((([int]$r.code) + $_ * 7919) % 1000000); "$(1002 + $_) eve $x" })
    Tap $wrong[0..3]
    $c = Api '/api/telegram/check' @{}
    $c = Api '/api/telegram/check' @{}
    Check '4 wrong codes (seen twice): still waiting' ($c.ok -and -not $c.done) $c.message
    Tap $wrong
    $c = Api '/api/telegram/check' @{}
    Check '5th wrong code cancels' (-not $c.ok -and $c.message -match 'cancelled') $c.message
    $r = Api '/api/telegram/start' @{}
    Tap @("1020 jon /start $($r.code)")
    $c = Api '/api/telegram/check' @{}
    Check 'the code from the link still pairs' ([bool]$c.done) $c.message

    # 3. the doorman (what the tray runs every 10 seconds)
    $dm = Join-Path $root 'doorman.ps1'
    @"
`$ErrorActionPreference = 'Stop'
. '$(Join-Path $oa 'status.ps1')'; . '$(Join-Path $oa 'agent-run.ps1')'; . '$(Join-Path $oa 'tg-doorman.ps1')'
Invoke-TgDoorman
"@ | Set-Content $dm -Encoding UTF8
    function Door { $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $dm 2>&1; [string]($o | Select-Object -Last 1) }
    $before = @(Sent).Count
    Tap @('1030 jon /status', '1031 eve /status', '1032 jon what can you do?')
    $n = Door
    $new = @(Sent | Select-Object -Skip $before)
    Check 'doorman answered 2 of Jon''s messages' ($n -eq '2') "handled $n"
    Check '/status answer' ([bool]($new | Where-Object { $_.chat_id -eq 555000111 -and $_.text -match '^OCC .* on ' -and $_.text -match 'Away mode: off' })) (($new | Select-Object -First 1).text -replace "`n", ' | ')
    Check 'anything else gets the help' ([bool]($new | Where-Object { $_.chat_id -eq 555000111 -and $_.text -match '/away' -and $_.text -match '/status' })) ''
    Check 'stranger ignored' (-not ($new | Where-Object { $_.chat_id -ne 555000111 })) ''
    $n = Door
    Check 'nothing answered twice' ($n -eq '0') "handled $n"
    $r = Api '/api/telegram/start' @{}
    Tap @('1040 jon hi')
    $n = Door
    Check 'doorman quiet while the page connects a phone' ($n -eq '0') "handled $n"
    $c = Api '/api/telegram/check' @{}
    Check 'the page still sees that message' ([bool](@($c.who) | Where-Object { $_.username -eq 'jon_test' })) ''
} catch { Say "ERROR: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"; $script:fails++ }
finally {
    foreach ($p in $procs) { try { if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force } } catch { } }
    Remove-Item Env:\OCC_TELEGRAM_API, Env:\OCC_AWAY_DIR -ErrorAction SilentlyContinue
    Say $(if ($script:fails) { "$($script:fails) FAILED" } else { 'ALL OK' })
    Say 'DONE'
}
