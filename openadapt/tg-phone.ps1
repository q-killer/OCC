# tg-phone.ps1 - talking to OCC from Telegram while away mode is off: shared by tg-doorman.ps1 (the tray reads the
# bot), tg-chat.ps1 (answers one message with the local model) and tg-relay.ps1 (passes a run's questions to the phone).
# Written by Claude. State lives in logs\away\phone (or $env:OCC_AWAY_DIR\phone for tests):
#   proposals.json  tasks the model suggested, waiting for Run it / Cancel     (id -> task, chat, message)
#   questions.json  a run's open questions sent as buttons                     (token -> run dir, question id, choices)
#   runs.json       runs started from the phone                                 (run dir, task, started)
#   chat.jsonl      the last messages both ways, so a reply can follow on from the one before
# Only the paired Telegram account gets here (tg-doorman.ps1 checks). Outbound HTTPS only.
if (-not (Get-Command Invoke-TgWith -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'telegram.ps1') }
if (-not (Get-Command Test-AwayOn -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'away-lib.ps1') }
if (-not (Get-Command Start-KitModelEngine -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'agent-run.ps1') }   # platform, trust

$script:PhoneDir = Join-Path $script:AwayDir 'phone'

# "Approve all this session": while on, the doorman runs consequential requests (send, reply, delete, buy, submit)
# without the Run it / Cancel prompt. You turn it on with the "Always this session" button or /trust on, off with
# /trust off; it also lapses on its own after a while so a forgotten "yes" can't linger. Nothing is stored but a flag.
function Test-SessionApprove {
    $f = Join-Path $script:AwayDir 'approve-session.json'
    if (-not (Test-Path $f)) { return $false }
    $t = try { Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null }
    if (-not $t -or -not $t.on -or -not $t.until) { return $false }
    try { if ((Get-Date) -gt [datetime]$t.until) { return $false } } catch { return $false }
    $true
}
function Set-SessionApprove([bool]$On, [int]$Hours = 8) {
    $f = Join-Path $script:AwayDir 'approve-session.json'
    if ($On) {
        New-Item -ItemType Directory -Force $script:AwayDir | Out-Null
        [IO.File]::WriteAllText($f, ([ordered]@{ on = $true; since = (Get-Date).ToString('o'); until = (Get-Date).AddHours($Hours).ToString('o') } | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
    } else { Remove-Item $f -Force -ErrorAction SilentlyContinue }
}

# A run's files are written by the agent while we read them: open them shared, never locked. ([IO.File]::ReadAll*
# allows other readers only, so the agent's next write failed with "permission denied" and the run crashed.)
function Read-SharedText([string]$Path) {
    $fs = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite, Delete')
    try { (New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)).ReadToEnd() } finally { $fs.Close() }
}

function Read-PhoneJson([string]$Name) {
    $f = Join-Path $script:PhoneDir $Name
    $o = if (Test-Path $f) { try { [IO.File]::ReadAllText($f, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { $null } }
    $h = [ordered]@{}
    if ($o) { foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = $p.Value } }
    $h
}
function Save-PhoneJson([string]$Name, $Obj) {
    New-Item -ItemType Directory -Force $script:PhoneDir | Out-Null
    $f = Join-Path $script:PhoneDir $Name
    [IO.File]::WriteAllText($f, (ConvertTo-Json -InputObject $Obj -Depth 6), (New-Object Text.UTF8Encoding($false)))
}
function New-PhoneToken { -join ((1..8) | ForEach-Object { 'abcdefghjkmnpqrstuvwxyz23456789'[(Get-Random -Maximum 31)] }) }

# chat.jsonl: who said what (owner / occ), newest last; kept to the last 40 lines.
function Add-PhoneChat([string]$Who, [string]$Text) {
    New-Item -ItemType Directory -Force $script:PhoneDir | Out-Null
    $f = Join-Path $script:PhoneDir 'chat.jsonl'
    $line = [ordered]@{ t = (Get-Date).ToString('s'); who = $Who; text = $Text.Substring(0, [math]::Min(1500, $Text.Length)) } | ConvertTo-Json -Compress
    $old = @(if (Test-Path $f) { [IO.File]::ReadAllLines($f, [Text.Encoding]::UTF8) })
    [IO.File]::WriteAllLines($f, [string[]](@($old | Select-Object -Last 39) + $line), (New-Object Text.UTF8Encoding($false)))
}
function Get-PhoneChat([int]$Last = 8) {
    $f = Join-Path $script:PhoneDir 'chat.jsonl'
    if (-not (Test-Path $f)) { return @() }
    @([IO.File]::ReadAllLines($f, [Text.Encoding]::UTF8) | Select-Object -Last $Last | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } })
}

# One message to the owner's chat, with optional buttons: @(@{ text = 'Run it'; data = 'p:abc:run' }, ...) on one row.
function Send-Phone([string]$Text, $Buttons = @(), [switch]$Quiet) {
    $cfg = Get-TgConfig
    if (-not $cfg) { return $null }
    if ($Text.Length -gt 4000) { $Text = $Text.Substring(0, 4000) + '...' }
    $b = [ordered]@{ chat_id = $cfg.Chat; text = $Text; disable_web_page_preview = $true; disable_notification = [bool]$Quiet }
    if (@($Buttons).Count) { $b.reply_markup = [ordered]@{ inline_keyboard = @(, @($Buttons | ForEach-Object { [ordered]@{ text = $_.text; callback_data = $_.data } })) } }
    $r = try { Invoke-TgWith $cfg.Token 'sendMessage' $b 15 } catch { $null }
    if ($r) { Add-PhoneChat 'occ' $Text }
    $r
}
# Takes the buttons off a message, so an old one can't be pressed twice.
function Clear-PhoneButtons([long]$MessageId) {
    $cfg = Get-TgConfig
    if (-not $cfg -or -not $MessageId) { return }
    try { $null = Invoke-TgWith $cfg.Token 'editMessageReplyMarkup' ([ordered]@{ chat_id = $cfg.Chat; message_id = $MessageId; reply_markup = [ordered]@{ inline_keyboard = @() } }) 10 } catch { }
}

# Hidden PowerShell for a helper script (the chat worker, a run's relay).
function Start-PhoneHelper([string]$Script, [string[]]$ScriptArgs) {
    $q = { param($x) if ($x -notmatch '[\s"]') { $x } else { '"' + ($x -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"' } }
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot $Script)) + $ScriptArgs
    $sp = @{ FilePath = (Get-KitShell); ArgumentList = (($a | ForEach-Object { & $q $_ }) -join ' '); PassThru = $true; WorkingDirectory = $PSScriptRoot }
    if ((Get-KitPlatform).IsWindows) { $sp.WindowStyle = 'Hidden' }
    Start-Process @sp
}

# A run of the agent for a task asked for on the phone: the same run folder and arguments as the page's own runs
# (frontdoor.ps1 Start-Agent), so the page lists it; its questions go to the phone (tg-relay.ps1). -> run dir, or an error.
#   -Journey  a taught task (journeys\learned-* or a recorded macro-*) to follow, with -Values for a recorded one
#   -Background  what it should know first (Get-PhoneBackground): goes into the run's request, after the task
function Start-PhoneRun([string]$Task, $Journey = $null, $Values = $null, [string]$Background = '', [switch]$RepairOk) {
    if (-not (Get-KitPolicy).unattended) { throw 'Your organization has switched off unattended runs.' }
    $macro = $Journey -and (Get-MacroCommand $Journey)
    if (-not $macro -and -not (Test-PolicyTask 'figure-it-out')) { throw 'Your organization has switched off the agent (policy.json).' }
    $py = Get-KitPython
    if (-not $py) { throw 'The kit''s Python isn''t installed yet (Setup > Python engine on the page).' }
    if (-not (Start-KitModelEngine)) { throw 'The model engine (Ollama) would not start.' }
    $slug = ($Task.ToLower() -replace '[^a-z0-9]+', '-').Trim('-'); if ($slug.Length -gt 34) { $slug = $slug.Substring(0, 34).Trim('-') }
    if (-not $slug) { $slug = 'task' }
    $dir = Join-Path $PSScriptRoot ('logs/agent/' + (Get-Date -Format 'yyyyMMdd-HHmmss') + "-phone-$slug")
    New-Item -ItemType Directory -Force $dir | Out-Null
    $req = if ($Background) { "$Task`n`nBACKGROUND (from the conversation with the owner on Telegram):`n$Background" } else { $Task }
    [IO.File]::WriteAllText((Join-Path $dir 'request.txt'), $req, (New-Object Text.UTF8Encoding($false)))
    $tasks = Join-Path $dir 'tasks.json'; $null = Export-AgentTasks $PSScriptRoot $tasks
    $s = try { ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'settings.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).agent } catch { $null }
    $approve = if ($s -and $s.approve -in 'cant_undo', 'changes', 'never') { [string]$s.approve } else { 'cant_undo' }
    $url = if ($env:OLLAMA_HOST -match '^https?://') { $env:OLLAMA_HOST } else { 'http://127.0.0.1:11434' }
    $a = @('-X', 'utf8', (Join-Path $PSScriptRoot 'agent/occ_agent.py'), '--ui', 'page', '--run-dir', $dir, '--task-file', (Join-Path $dir 'request.txt'),
           '--tasks', $tasks, '--ollama', $url, '--approve', $approve, '--max-steps', [string]$(if ($s.max_steps) { [int]$s.max_steps } else { 30 }))
    if ($s.context) { $a += '--ctx', [string][int]$s.context }
    if ($s.model) { $a += '--model', [string]$s.model }
    if (Get-Command Get-VramGB -ErrorAction SilentlyContinue) { $env:FK_VRAM_GB = [string](Get-VramGB) }   # the agent sizes its model by it
    if ($RepairOk) { $a += '--repair-ok' }                         # owner said "do whatever is necessary": contained repair runs without a prompt
    if ($Journey -and $macro) {                                   # a recorded task: replayed, values from the phone
        $vals = [ordered]@{}; if ($Values) { foreach ($k in @($Values.Keys)) { $vals[$k] = [string]$Values[$k] } }
        $pf = Join-Path $dir 'params.json'
        [IO.File]::WriteAllText($pf, (ConvertTo-Json -InputObject $vals -Compress), (New-Object Text.UTF8Encoding($false)))
        $a += '--macro', $Journey.dir, '--params', "@$pf", '--log-journey'
        if (-not (Test-PolicyTask 'figure-it-out')) { $a += '--unattended' }
    } elseif ($Journey) { $a += '--learned', $Journey.dir }      # a task the agent worked out and saved
    $in = Join-Path $dir 'stdin.txt'; [IO.File]::WriteAllText($in, '')
    $q = { param($x) if ($x -eq '') { '""' } elseif ($x -notmatch '[\s"]') { $x } else { '"' + ($x -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"' } }
    $sp = @{ FilePath = $py; ArgumentList = (($a | ForEach-Object { & $q $_ }) -join ' '); PassThru = $true; WorkingDirectory = $dir
             RedirectStandardOutput = (Join-Path $dir 'stdout.txt'); RedirectStandardError = (Join-Path $dir 'stderr.txt'); RedirectStandardInput = $in }
    if ((Get-KitPlatform).IsWindows) { $sp.WindowStyle = 'Hidden' }
    $p = Start-Process @sp
    $runs = Read-PhoneJson 'runs.json'
    $runs[(Split-Path $dir -Leaf)] = [ordered]@{ dir = $dir; task = $Task; started = (Get-Date).ToString('o'); pid = $p.Id }
    Save-PhoneJson 'runs.json' $runs
    $null = Start-PhoneHelper 'tg-relay.ps1' @('-RunDir', $dir)
    $dir
}
function Test-PhoneRunAlive([string]$Dir) {
    $hb = Join-Path $Dir 'heartbeat'
    (Test-Path $hb) -and ((Get-Date) - (Get-Item $hb).LastWriteTime).TotalSeconds -lt 15
}
# Phone runs still going (newest first).
function Get-PhoneRuns {
    $runs = Read-PhoneJson 'runs.json'
    @($runs.Values | Where-Object { $_.dir -and (Test-PhoneRunAlive $_.dir) } | Sort-Object { [string]$_.started } -Descending)
}
# An answer to a run's question: the same inbox line the page writes (frontdoor.ps1 /api/agent/reply).
function Send-RunAnswer([string]$Dir, [string]$Qid, [string]$Text) {
    $line = ([ordered]@{ id = $Qid; text = $Text; t = (Get-Date).ToString('s') } | ConvertTo-Json -Compress) + "`n"
    [IO.File]::AppendAllText((Join-Path $Dir 'inbox.jsonl'), $line, (New-Object Text.UTF8Encoding($false)))
}

# Would this plan send something, reply as the owner, delete, buy or submit? Then it waits for Run it on the phone.
# The model's own flag counts, the wording of the plan itself counts (either one is enough), and so does a taught task
# marked irreversible. Words as well as the flag: a small model can miss it, and a needless button only costs a tap.
$script:PhoneConsequential = '(?i)\b(send|sends|sending|e-?mail (?:it|them|him|her|back)|reply|replies|respond|forward|post|publish|tweet|' +
    'message (?:him|her|them|the seller|the buyer|back)|text (?:him|her|them)|delete|deletes|remove|erase|wipe|trash|empty the|uninstall|format|' +
    'buy|purchase|order|pay|payment|checkout|check out|subscribe|book|reserve|submit|apply|sign up|register|transfer|donate|bid|accept the offer)\b'
function Test-PhoneConsequential([string]$Task, [bool]$ModelSays, $Journey = $null) {
    $why = @()
    if ($ModelSays) { $why += 'the model flagged it' }
    if ($Task -match $script:PhoneConsequential) { $why += "it says '$($Matches[1])'" }
    if ($Journey -and [string]$Journey.risk -eq 'irreversible') { $why += 'that taught task is marked irreversible' }
    $why -join '; '
}

# ---- what OCC remembers between messages, like an assistant would -----------------------------------------------------
# memory.jsonl: facts the owner told it (people, dates, passes, preferences, constraints), one per line, newest last.
function Get-PhoneMemory([int]$Last = 40) {
    $f = Join-Path $script:PhoneDir 'memory.jsonl'
    if (-not (Test-Path $f)) { return @() }
    @([IO.File]::ReadAllLines($f, [Text.Encoding]::UTF8) | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } } | Where-Object { $_.text } | Select-Object -Last $Last)
}
function Add-PhoneMemory([string[]]$Facts) {
    $have = @(Get-PhoneMemory 200 | ForEach-Object { ([string]$_.text).Trim().ToLower() })
    $new = @($Facts | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ -and $_.Length -le 300 -and $have -notcontains $_.ToLower() } | Select-Object -Unique)
    if (-not $new) { return 0 }
    New-Item -ItemType Directory -Force $script:PhoneDir | Out-Null
    $f = Join-Path $script:PhoneDir 'memory.jsonl'
    $lines = @($new | ForEach-Object { [ordered]@{ t = (Get-Date).ToString('s'); text = $_ } | ConvertTo-Json -Compress })
    $old = @(if (Test-Path $f) { [IO.File]::ReadAllLines($f, [Text.Encoding]::UTF8) })
    [IO.File]::WriteAllLines($f, [string[]](@($old + $lines) | Select-Object -Last 200), (New-Object Text.UTF8Encoding($false)))
    $new.Count
}
# Runs started from the phone, newest first, with what they found (tg-relay.ps1 saves the result when one ends).
function Get-PhoneRunHistory([int]$Last = 4) {
    $runs = Read-PhoneJson 'runs.json'
    @($runs.Values | Where-Object { $_.dir } | Sort-Object { [string]$_.started } -Descending | Select-Object -First $Last | ForEach-Object {
        [pscustomobject]@{ task = [string]$_.task; started = [string]$_.started; outcome = [string]$_.outcome; result = [string]$_.result
                           dir = [string]$_.dir; alive = (Test-PhoneRunAlive ([string]$_.dir)) } })
}
# What a run (and the chat model) should know before it starts: today, the owner's facts, and what was found already.
function Get-PhoneBackground([int]$Results = 3) {
    $b = @("Today is $((Get-Date).ToString('dddd, MMMM d, yyyy')). Dates the owner gives without a year are the next such date.")
    $mem = @(Get-PhoneMemory)
    if ($mem) { $b += "What the owner has told you (keep to it):`n" + (@($mem | ForEach-Object { "- $($_.text)" }) -join "`n") }
    $done = @(Get-PhoneRunHistory 8 | Where-Object { $_.result } | Select-Object -First $Results)
    if ($done) {
        $b += "What earlier runs found (newest first; build on it, don't redo it unless asked):`n" + (@($done | ForEach-Object {
            $r = $_.result; if ($r.Length -gt 1500) { $r = $r.Substring(0, 1500) + '...' }
            "- [$($_.started.Substring(0, 16).Replace('T', ' '))] $($_.task)`n  $($_.outcome): $($r -replace "`r?`n", "`n  ")" }) -join "`n")
    }
    $b -join "`n`n"
}
