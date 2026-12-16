# Run: powershell -ExecutionPolicy Bypass -File tools\occ-test\tg-connect-test.ps1 -Kit <a COPY of the kit>   (results in Documents\occ-tests)
# tg-connect-test.ps1 - connecting Telegram from the page, and the bot answering while away mode is off. Written by Claude.
# Uses a stand-in Telegram on 127.0.0.1 (mock_telegram.py) and the kit copy's own page helper; never the real bot.
#   1. the code is 6 digits; any message to the bot shows "Is this you?" and Connect pairs that person
#   2. Connect for someone who didn't write is refused; 5 wrong codes cancel the code; the code itself still works
#   3. the tray's doorman (tg-doorman.ps1): /status; strangers ignored; plain words answered by the model (a stand-in
#      Ollama); a request comes back as a task with Run it / Cancel and runs only on Run it; a run's questions come
#      with buttons (tg-relay.ps1) and a typed reply answers them; /stop; the result; quiet while the page connects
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

    # 3. the doorman (what the tray runs every 10 seconds): plain words go to the model in the background
    $env:OLLAMA_HOST = "http://127.0.0.1:$TgPort"                          # the stand-in also plays the model engine
    $dm = Join-Path $root 'doorman.ps1'
    @"
`$ErrorActionPreference = 'Stop'
. '$(Join-Path $oa 'status.ps1')'; . '$(Join-Path $oa 'agent-run.ps1')'; . '$(Join-Path $oa 'tg-doorman.ps1')'
Invoke-TgDoorman
"@ | Set-Content $dm -Encoding UTF8
    function Door { $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $dm 2>&1; [string]($o | Select-Object -Last 1) }
    function WaitSent([scriptblock]$match, [int]$secs = 90) { for ($i = 0; $i -lt $secs; $i++) { $h = @(Sent | Where-Object $match); if ($h) { return $h[-1] }; Start-Sleep 1 }; $null }
    $before = @(Sent).Count
    Tap @('1030 jon /status', '1031 eve /status', '1032 jon what can you do?')
    $n = Door
    Check 'doorman handled 2 of Jon''s messages' ($n -eq '2') "handled $n"
    $new = @(Sent | Select-Object -Skip $before)
    Check '/status answer' ([bool]($new | Where-Object { $_.chat_id -eq 555000111 -and $_.text -match '^OCC .* on ' -and $_.text -match 'Away mode: off' })) (($new | Select-Object -First 1).text -replace "`n", ' | ')
    Check 'stranger ignored' (-not ($new | Where-Object { $_.chat_id -ne 555000111 })) ''
    $ans = WaitSent { $_.text -like 'Mock answer: what can you do*' }
    Check 'plain words answered by the model' ([bool]$ans) $(if ($ans) { $ans.text } else { "nothing; worker log: $(Get-Content (Join-Path $away 'phone\chat-worker.log') -Raw -ErrorAction SilentlyContinue)" })
    $llm = @(Get-Content (Join-Path $tgs 'llm.jsonl') -Encoding UTF8 -ErrorAction SilentlyContinue | ForEach-Object { $_ | ConvertFrom-Json })
    Check 'the model was told this PC''s status' ([bool]($llm | Where-Object { $_.messages[0].content -match 'Facts about this PC' -and $_.messages[0].content -match $env:COMPUTERNAME })) ''
    $n = Door
    Check 'nothing answered twice' ($n -eq '0') "handled $n"

    # a request: comes back as a task with Run it / Cancel, and nothing runs until Run it
    Tap @('1040 jon find me a prius on marketplace')
    $null = Door
    $prop = WaitSent { $_.text -match 'Task: Search Facebook Marketplace' -and $_.reply_markup }
    $btn = if ($prop) { @($prop.reply_markup.inline_keyboard[0] | ForEach-Object { $_.callback_data }) } else { @() }
    Check 'a request becomes a task with Run it / Cancel' ($btn.Count -eq 2 -and $btn[0] -match '^p:[a-z0-9]{8}:run$' -and $btn[1] -match ':no$') ($btn -join ' ')
    Check 'the conversation so far went to the model' ([bool](@(Get-Content (Join-Path $tgs 'llm.jsonl') -Encoding UTF8 | Select-Object -Last 1 | ConvertFrom-Json).messages[1].content -match 'Conversation so far')) ''
    if ($btn.Count -eq 2) {
        Tap @("1041 jon !cb:$($btn[1])")
        $null = Door
        Check 'Cancel cancels' ([bool](WaitSent { $_.text -eq 'Cancelled.' } 5)) ''
        Tap @("1042 jon !cb:$($btn[0])")
        $null = Door
        Check 'Run it after Cancel: that one is gone' ([bool](@(Get-Content (Join-Path $tgs 'edits.jsonl') -Encoding UTF8 | ForEach-Object { $_ | ConvertFrom-Json }) | Where-Object { $_.method -eq 'answerCallbackQuery' -and $_.text -eq 'That one is gone.' })) ''
    }
    Tap @('1050 jon look on marketplace for a prius please')
    $null = Door
    $prop = WaitSent { $_.text -match 'Task: Search' -and $_.reply_markup -and $_._message_id -gt $prop._message_id }
    if ($prop) {
        Tap @("1051 jon !cb:$(@($prop.reply_markup.inline_keyboard[0])[0].callback_data)")
        $null = Door
        $r = WaitSent { $_.text -like 'Couldn''t start it*' -or $_.text -like 'Started:*' } 10
        Check 'Run it starts the agent, or says why not (this copy has no Python)' ([bool]($r -and $r.text -match 'Python')) $(if ($r) { $r.text } else { 'no reply' })
    } else { Check 'second task proposal' $false 'none' }

    # a run's questions on the phone (tg-relay.ps1), with a stand-in run folder
    $rd = Join-Path $oa ('logs\agent\' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-phone-test-run'); New-Item -ItemType Directory -Force $rd | Out-Null
    [IO.File]::WriteAllText((Join-Path $rd 'request.txt'), 'test task')
    $hb = Start-Process powershell -ArgumentList '-NoProfile', '-Command', "for(`$i=0;`$i -lt 90;`$i++){ Set-Content '$rd\heartbeat' x; Start-Sleep 2 }" -PassThru -WindowStyle Hidden; $procs += $hb
    Start-Sleep 1
    $evf = Join-Path $rd 'events.jsonl'
    function Ev($o) { [IO.File]::AppendAllText($evf, (($o | ConvertTo-Json -Compress) + "`n"), (New-Object Text.UTF8Encoding($false))) }
    Ev ([ordered]@{ n = 1; kind = 'approve'; text = 'Click Delete on the old draft'; id = 'aaaaaaaaaa'; choices = @('Yes, do it', 'No', 'Always, in this run'); why = 'it cannot be undone' })
    $rl = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $oa 'tg-relay.ps1')`"", '-RunDir', "`"$rd`"" -PassThru -WindowStyle Hidden; $procs += $rl
    $qm = WaitSent { $_.text -like 'OK to do this? Click Delete*' -and $_.reply_markup } 30
    $qb = if ($qm) { @($qm.reply_markup.inline_keyboard[0] | ForEach-Object { $_.callback_data }) } else { @() }
    Check 'a run''s approval comes with its 3 buttons' ($qb.Count -eq 3 -and $qb[0] -match '^q:[a-z0-9]{8}:0$') ($qb -join ' ')
    if ($qb) {
        Tap @("1060 jon !cb:$($qb[0])")
        $null = Door
        $inb = Get-Content (Join-Path $rd 'inbox.jsonl') -Raw -ErrorAction SilentlyContinue
        Check 'the button''s answer reaches the run' ($inb -match '"id":"aaaaaaaaaa"' -and $inb -match '"text":"Yes, do it"') "$inb"
    }
    Ev ([ordered]@{ n = 2; kind = 'answer'; text = 'Yes, do it'; id = 'aaaaaaaaaa' })
    Ev ([ordered]@{ n = 3; kind = 'ask'; text = 'Which draft, the red or the blue one?'; id = 'bbbbbbbbbb'; choices = @() })
    $null = WaitSent { $_.text -like 'Which draft*' } 30
    Tap @('1070 jon the blue one')
    $n = Door
    $inb = Get-Content (Join-Path $rd 'inbox.jsonl') -Raw -ErrorAction SilentlyContinue
    Check 'a typed reply answers the open question' ($inb -match '"id":"bbbbbbbbbb"' -and $inb -match '"text":"the blue one"') "$inb"
    Check 'and the model was not asked' (-not (@(Get-Content (Join-Path $tgs 'llm.jsonl') -Encoding UTF8) | Where-Object { $_ -match 'the blue one' })) ''
    $runs = [ordered]@{ (Split-Path $rd -Leaf) = [ordered]@{ dir = $rd; task = 'test task'; started = (Get-Date).ToString('o') } }
    [IO.File]::WriteAllText((Join-Path $away 'phone\runs.json'), ($runs | ConvertTo-Json -Depth 4))
    Tap @('1080 jon /stop')
    $null = Door
    Check '/stop stops a run started from the phone' (Test-Path (Join-Path $rd 'stop')) ''
    Ev ([ordered]@{ n = 4; kind = 'answer'; text = 'the blue one'; id = 'bbbbbbbbbb' })
    Ev ([ordered]@{ n = 5; kind = 'end'; text = 'Deleted the blue draft.'; outcome = 'done'; steps = 3 })
    $fin = WaitSent { $_.text -like 'Done (3 steps): test task*' } 30
    Check 'the result comes to the phone' ([bool]($fin -and $fin.text -match 'Deleted the blue draft')) $(if ($fin) { $fin.text -replace "`n", ' | ' } else { 'none' })
    for ($i = 0; $i -lt 10 -and -not $rl.HasExited; $i++) { Start-Sleep 1 }
    Check 'the relay ends with the run' ($rl.HasExited) ''

    # while the page connects a phone, the doorman stays out of the way
    $r = Api '/api/telegram/start' @{}
    Tap @('1090 jon hi')
    $n = Door
    Check 'doorman quiet while the page connects a phone' ($n -eq '0') "handled $n"
    $c = Api '/api/telegram/check' @{}
    Check 'the page still sees that message' ([bool](@($c.who) | Where-Object { $_.username -eq 'jon_test' })) ''
} catch { Say "ERROR: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"; $script:fails++ }
finally {
    foreach ($p in $procs) { try { if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force } } catch { } }
    Remove-Item Env:\OCC_TELEGRAM_API, Env:\OCC_AWAY_DIR, Env:\OLLAMA_HOST -ErrorAction SilentlyContinue
    Say $(if ($script:fails) { "$($script:fails) FAILED" } else { 'ALL OK' })
    Say 'DONE'
}
