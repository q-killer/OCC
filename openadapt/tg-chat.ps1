# tg-chat.ps1 - answers the owner's Telegram messages with the local model, while away mode is off. Written by Claude.
# Started hidden by tg-doorman.ps1 (the tray), one per batch of messages, so the tray never waits on the model.
#   -MessageFile  logs\away\phone\in-<id>.txt (the message; deleted when read)
# It works like an assistant that remembers: it sees the conversation, what the owner told it before (memory.jsonl,
# which it adds to), what earlier runs found, and what is running now. The model then:
#   answer    replies;
#   tell_run  passes the message to the run in progress (a correction or an extra detail), instead of a second run;
#   task      starts a run, with all of that as its background. It runs at once, unless the plan would send something,
#             reply as the owner, delete, buy or submit (Test-PhoneConsequential): then the phone gets Run it / Cancel.
#             A taught task the trust ladder rates "auto" (trust.ps1) runs at once either way.
# Messages sent close together get one answer: a worker that sees a newer one waiting leaves it to that one.
param([Parameter(Mandatory)][string]$MessageFile)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'tg-phone.ps1')
if (-not (Get-Command Invoke-LLM -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'llm.ps1') }
if (-not (Get-Command Get-OccStatus -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'status.ps1') }
$log = Join-Path $script:PhoneDir 'chat-worker.log'
function Note([string]$m) { try { Add-Content $log "$((Get-Date).ToString('s'))  $m" -Encoding UTF8 } catch { } }
$me = Split-Path $MessageFile -Leaf
function Test-Superseded {     # a newer message came in: its worker answers everything since OCC last spoke
    $l = Join-Path $script:PhoneDir 'latest.txt'
    (Test-Path $l) -and ([IO.File]::ReadAllText($l).Trim() -ne $me)
}

$text = [IO.File]::ReadAllText($MessageFile, [Text.Encoding]::UTF8).Trim()
Remove-Item $MessageFile -Force -ErrorAction SilentlyContinue
if (-not $text) { return }
Start-Sleep -Seconds 4                                         # a second message often follows the first
if (Test-Superseded) { Note "left '$text' to the newer message's worker"; return }

try {
    if (-not (Start-KitModelEngine)) { $null = Send-Phone 'The model engine (Ollama) isn''t running and would not start, so I can only do /status and /away right now.'; return }
    $s = try { Get-OccStatus } catch { $null }
    $facts = @("Computer: $env:COMPUTERNAME. Now: $((Get-Date).ToString('dddd, MMMM d, yyyy HH:mm')).")
    if ($s) { $facts += "Page $(if ($s.Page) { 'open' } else { 'closed' }). Model engine $(if ($s.Ollama) { 'ready' } else { 'off' })." }
    $tj = Join-Path $script:PhoneDir 'tasks.json'
    $null = Export-AgentTasks $PSScriptRoot $tj
    $saved = @(try { [IO.File]::ReadAllText($tj, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { @() }) | ForEach-Object { "- $($_.title)" } | Select-Object -First 30
    if ($saved) { $facts += "Saved tasks the agent can use:`n$($saved -join "`n")" }
    $taught = @(Get-KitJourneys $PSScriptRoot | Where-Object { Test-TaughtReplay $_ })
    if ($taught) {
        $facts += "Taught tasks (put the id in saved_task when one fits the request; fill its values):`n" + (@($taught | ForEach-Object {
            $ps = @(@($_.params) | Where-Object { $_ } | ForEach-Object { "$($_.name)$(if ($_.required) { '*' })" })
            "- $($_.id): $($_.title)$(if ($ps) { " (values: $($ps -join ', '))" })" }) -join "`n")
    }
    $live = @(Get-PhoneRuns)                                   # runs from the phone still going, newest first
    $running = if ($live) { "RUNNING NOW (started $($live[0].started.Substring(11, 5))): $(((([string]$live[0].task) -split "`r?`n")[0]))" } else { 'Nothing is running now.' }
    $background = Get-PhoneBackground 3
    # The conversation: everything up to OCC's last reply is history; the owner's lines after it are what to answer.
    $chat = @(Get-PhoneChat 24)
    $lastOcc = -1; for ($i = $chat.Count - 1; $i -ge 0; $i--) { if ($chat[$i].who -ne 'owner') { $lastOcc = $i; break } }
    $newOwner = @(if ($lastOcc -lt $chat.Count - 1) { $chat[($lastOcc + 1)..($chat.Count - 1)] | Where-Object { $_.who -eq 'owner' } | ForEach-Object { [string]$_.text } })
    if (-not $newOwner) { $newOwner = @($text) }
    $hist = @(if ($lastOcc -ge 0) { $chat[0..$lastOcc] | Select-Object -Last 16 | ForEach-Object { "$(if ($_.who -eq 'owner') { 'Owner' } else { 'OCC' }): $($_.text)" } })

    $system = @"
You are Open Cruise Control (OCC), the owner's own assistant running locally on their Windows PC, chatting with them on
Telegram. Act like a good personal assistant: remember what they told you and what you already found, build on it,
and never ask for something they already said. Be direct, friendly and brief (under 150 words), plain text, no markdown.
OCC has an agent that can use this PC for them: it sees the screen and uses the mouse, keyboard, browser (with their
sign-ins) and files. It can look things up on the web, check sites (airlines, Facebook Marketplace, email, shops),
open and organise files, run the saved tasks below, and similar.
Decide "kind":
- "answer": you can answer from what you know, the facts and background below (including what earlier runs found:
  totals, comparisons and follow-up questions about those results need no new run), small talk, or what OCC can do.
  If a request is too vague to act on, ask the one question that matters.
- "tell_run": something is RUNNING NOW and the message adds to it or corrects it (a detail, a date, "two people",
  "skip X"). Put the instruction for the run in "task". Not for a different request.
- "task": the owner wants something done, checked, found or looked up that the background does not already answer.
  Write "task" as one complete instruction for the agent: every detail from the conversation and the owner's facts
  that matters (who, how many, dates with the year, places, constraints, passes, preferences). The agent sees only
  the task and the background, not this chat. "reply" says in one sentence what it will do; never claim it is done.
  "consequential": true if doing it would send a message or email, reply or post as the owner, delete or remove
  anything, buy or pay, or submit a form; false for looking, checking, finding, reading, opening and organising.
  "saved_task": a taught task's id if one does exactly this, else "". "values": its values, if it has any.
"remember": new durable facts the owner states in their new message(s) that will matter later: people and their
relation, travel dates, places, counts, passes or memberships, preferences, constraints. Short, one fact each, in
your words ("Lisa (traveling with the owner) has an Alaska Airlines companion pass"). Not things already listed
under "What the owner has told you". [] if none.
Facts about this PC right now:
$($facts -join "`n")
$running

$background
"@
    $user = $(if ($hist) { "Conversation so far:`n$($hist -join "`n")`n`n" } else { '' }) +
            "$(if ($newOwner.Count -gt 1) { 'New messages' } else { 'New message' }) from the owner:`n$($newOwner -join "`n")"
    $str = [ordered]@{ type = 'string' }
    $schema = [ordered]@{ type = 'object'; required = @('kind', 'reply', 'task', 'consequential', 'saved_task', 'values', 'remember')
                          properties = [ordered]@{ kind = [ordered]@{ type = 'string'; enum = @('answer', 'task', 'tell_run') }; reply = $str; task = $str
                                                   consequential = [ordered]@{ type = 'boolean' }; saved_task = $str
                                                   values = [ordered]@{ type = 'array'; items = [ordered]@{ type = 'object'; required = @('name', 'value'); properties = [ordered]@{ name = $str; value = $str } } }
                                                   remember = [ordered]@{ type = 'array'; items = $str } } }
    $cfgUrl = if ($env:OLLAMA_HOST -match '^https?://') { $env:OLLAMA_HOST } else { 'http://127.0.0.1:11434' }
    $model = Select-Model -Role writer -Url $cfgUrl
    $t0 = Get-Date
    $r = (Invoke-LLM -System $system -User $user -Schema $schema -Model $model -Url $cfgUrl -MaxTokens 900 -Temperature 0.2 -TimeoutSec 240).Data
    Note "model $model, $([int]((Get-Date) - $t0).TotalSeconds) s, $($newOwner.Count) message(s): kind=$($r.kind) consequential=$($r.consequential) saved=$($r.saved_task) remember=$(@($r.remember).Count) task=$($r.task)"
    if (Test-Superseded) { Note 'a newer message came in while thinking: left it to that worker'; return }
    $n = Add-PhoneMemory @($r.remember | ForEach-Object { [string]$_ })
    if ($n) { Note "remembered $n new fact(s): $(@($r.remember) -join ' | ')" }
    $reply = ([string]$r.reply).Trim()
    $task = ([string]$r.task).Trim()
    if ($r.kind -eq 'tell_run' -and $live -and $task) {
        Send-RunAnswer ([string]$live[0].dir) 'say' $task                   # the agent reads it at its next step
        Note "told the run in progress: $task"
        $null = Send-Phone "$(if ($reply) { $reply } else { 'Passed that on.' })`n(Told the run in progress: $task)"
        return
    }
    if (-not $task) {                                        # a real answer: nothing to run
        $null = Send-Phone $(if ($reply) { $reply } else { 'Sorry, I didn''t get an answer from the model. Try again in a moment.' })
        return
    }
    # A non-empty task means the model means to DO something. The small model sometimes labels that "answer" while
    # still filling task (seen 2026-12-16: it said "I will check your Wi-Fi adapter" but kind=answer, so nothing ran
    # and OCC looked like it was working when it wasn't). A filled task runs, whatever the label says.
    if ($r.kind -eq 'answer') { Note "model labelled it 'answer' but filled a task; running it: $task" }
    $background = Get-PhoneBackground 3                       # again: it may have just learned something
    # A taught task? Only one the model named exactly, with every required value filled in.
    $j = $null; $vals = [ordered]@{}; $trust = $null
    if ([string]$r.saved_task) {
        $j = $taught | Where-Object { $_.id -eq [string]$r.saved_task } | Select-Object -First 1
        foreach ($v in @($r.values)) { if ($v -and $v.name) { $vals[[string]$v.name] = [string]$v.value } }
        $missing = @(@($j.params) | Where-Object { $_ -and $_.required -and -not $vals[$_.name] -and -not $_.default } | ForEach-Object { $_.name })
        if ($j -and $missing) { Note "saved task $($j.id) missing $($missing -join ', '): plain agent task instead"; $j = $null }
        if ($j) {
            foreach ($p in @($j.params) | Where-Object { $_ -and $_.default -and -not $vals[$_.name] }) { $vals[$p.name] = [string]$p.default }
            $set = try { [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'settings.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { $null }
            $trust = Get-TrustLevel -Journey $j -LogFile (Join-Path $PSScriptRoot 'logs/journeys.jsonl') -Settings $set
        }
    }
    $wait = if ($j -and $trust.Level -eq 'auto') { '' } else { Test-PhoneConsequential $task ([bool]$r.consequential) $j }
    $autoAppr = $false
    if ($wait -and (Test-SessionApprove)) { $autoAppr = $true; $wait = '' }   # "approve all this session" is on: run without asking
    Note "decision: $(if ($wait) { "ask first ($wait)" } elseif ($autoAppr) { 'run now (approve-all on)' } else { 'run now' })$(if ($j) { "; taught task $($j.id), trust $($trust.Level)" })"
    if ($wait) {
        $id = New-PhoneToken
        $what = if ($j) { "Taught task: $($j.title)`n" } else { '' }
        $msg = Send-Phone "$(if ($reply) { $reply } else { 'I can do that on the PC.' })`n`n$($what)Task: $task`n`nThis one waits for you: $wait." @(@{ text = 'Run it'; data = "p:$id`:run" }, @{ text = 'Always this session'; data = "p:$id`:all" }, @{ text = 'Cancel'; data = "p:$id`:no" })
        $props = Read-PhoneJson 'proposals.json'
        foreach ($k in @($props.Keys)) { if (((Get-Date) - [datetime]$props[$k].created).TotalHours -gt 24) { $props.Remove($k) } }   # old ones go
        $props[$id] = [ordered]@{ task = $task; journey = $(if ($j) { $j.id } else { '' }); values = $vals; background = $background
                                  created = (Get-Date).ToString('o'); message = $(if ($msg) { [long]$msg.message_id } else { 0 }) }
        Save-PhoneJson 'proposals.json' $props
        return
    }
    try {
        # "Do whatever is necessary" from the owner unlocks a default yes for the contained repair steps (driver
        # uninstall/reinstall, device/service reset); restart and the dangerous set still ask (enforced in the agent).
        $repairOk = [bool](@($newOwner) -match '\bdo whatever(?:''s| is| it)?\s+(?:necessary|needed|takes|required)\b|\bwhatever(?:''s| is)?\s+necessary\b')
        $null = Start-PhoneRun $task $j $vals $background -RepairOk:$repairOk
        $lead = if ($j -and $trust.Level -eq 'auto') { "Running your taught task '$($j.title)' (trusted to run on its own)." } elseif ($reply) { $reply } else { 'On it.' }
        if ($autoAppr) { $lead = "$lead (ran without asking - approve-all is on; /trust off to stop)" }
        $also = if ($live) { "`n(Also still running: $(((([string]$live[0].task) -split "`r?`n")[0])). /stop stops both.)" } else { '' }
        $null = Send-Phone "$lead`nTask: $task`nI'll send any question it has, a line every 5 minutes, and the result. /stop stops it.$also"
    } catch { $null = Send-Phone "Couldn't start it: $($_.Exception.Message)" }
} catch {
    Note "error: $($_.Exception.Message)"
    $null = Send-Phone "I couldn't answer that: $($_.Exception.Message)"
}
