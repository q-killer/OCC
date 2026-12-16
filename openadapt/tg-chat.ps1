# tg-chat.ps1 - answers one Telegram message from the owner with the local model, while away mode is off. Written by Claude.
# Started hidden by tg-doorman.ps1 (the tray), one per message, so the tray never waits on the model.
#   -MessageFile  logs\away\phone\in-<id>.txt (the message text; deleted when read)
# The model either answers (kind "answer") or turns the message into a task for the agent (kind "task"). A task runs
# at once, unless the plan would send something, reply as the owner, delete, buy or submit (Test-PhoneConsequential):
# then the phone gets "Run it / Cancel" and nothing happens until Run it. A taught task the trust ladder rates "auto"
# (trust.ps1) runs at once either way. During any run, the agent's own approvals still come to the phone as buttons.
param([Parameter(Mandatory)][string]$MessageFile)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'tg-phone.ps1')
if (-not (Get-Command Invoke-LLM -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'llm.ps1') }
if (-not (Get-Command Get-OccStatus -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'status.ps1') }
$log = Join-Path $script:PhoneDir 'chat-worker.log'
function Note([string]$m) { try { Add-Content $log "$((Get-Date).ToString('s'))  $m" -Encoding UTF8 } catch { } }

$text = [IO.File]::ReadAllText($MessageFile, [Text.Encoding]::UTF8).Trim()
Remove-Item $MessageFile -Force -ErrorAction SilentlyContinue
if (-not $text) { return }

try {
    if (-not (Start-KitModelEngine)) { $null = Send-Phone 'The model engine (Ollama) isn''t running and would not start, so I can only do /status and /away right now.'; return }
    # What it knows: this PC's state, the saved tasks, the last runs, and the conversation so far.
    $s = try { Get-OccStatus } catch { $null }
    $facts = @("Computer: $env:COMPUTERNAME. Time: $((Get-Date).ToString('dddd yyyy-MM-dd HH:mm')).")
    if ($s) {
        $facts += "OCC version $($s.Version). Page $(if ($s.Page) { 'open' } else { 'closed' }). Model engine $(if ($s.Ollama) { 'ready' } else { 'off' })."
        $facts += $(if ($s.AgentRuns) { 'Agent working on: ' + (@($s.AgentRuns | ForEach-Object { $_.Task -replace '\s+', ' ' }) -join '; ') } else { 'Agent: idle.' })
        if ($s.RestartReason) { $facts += "Windows is waiting to restart ($($s.RestartReason))." }
    }
    $tj = Join-Path $script:PhoneDir 'tasks.json'
    $null = Export-AgentTasks $PSScriptRoot $tj
    $saved = @(try { [IO.File]::ReadAllText($tj, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { @() }) | ForEach-Object { "- $($_.title)" } | Select-Object -First 30
    if ($saved) { $facts += "Saved tasks it can run:`n$($saved -join "`n")" }
    $taught = @(Get-KitJourneys $PSScriptRoot | Where-Object { Test-TaughtReplay $_ })
    if ($taught) {
        $facts += "Taught tasks (put the id in saved_task when one fits the request; fill its values):`n" + (@($taught | ForEach-Object {
            $ps = @(@($_.params) | Where-Object { $_ } | ForEach-Object { "$($_.name)$(if ($_.required) { '*' })" })
            "- $($_.id): $($_.title)$(if ($ps) { " (values: $($ps -join ', '))" })" }) -join "`n")
    }
    $recent = @(Get-ChildItem (Join-Path $PSScriptRoot 'logs/agent') -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 5 | ForEach-Object {
        $st = try { [IO.File]::ReadAllText((Join-Path $_.FullName 'state.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { $null }
        $req = try { ([IO.File]::ReadAllText((Join-Path $_.FullName 'request.txt'), [Text.Encoding]::UTF8) -replace '\s+', ' ').Trim() } catch { '' }
        if ($req) { "- $($_.Name.Substring(0, 13)): $($req.Substring(0, [math]::Min(120, $req.Length))) -> $(if ($st.outcome) { $st.outcome } else { 'unfinished' })$(if ($st.answer) { ': ' + ([string]$st.answer).Substring(0, [math]::Min(200, ([string]$st.answer).Length)) })" } })
    if ($recent) { $facts += "Recent agent runs (newest first):`n$($recent -join "`n")" }
    $hist = @(Get-PhoneChat 10 | Select-Object -SkipLast 1 | ForEach-Object { "$(if ($_.who -eq 'owner') { 'Owner' } else { 'OCC' }): $($_.text)" })

    $system = @"
You are Open Cruise Control (OCC), the owner's own assistant running locally on their Windows PC. You are chatting
with the owner on Telegram. Be direct, friendly and brief (under 120 words), plain text, no markdown.
OCC has an agent that can use this PC for them: it sees the screen and uses the mouse, keyboard, browser (with their
sign-ins) and files. It can look things up on the web, check sites (Facebook Marketplace, email, shops), open and
organise files, run the saved tasks below, and similar.
Decide:
- kind "task": the owner wants something done, checked, found, looked up or changed, or asks about anything current
  (prices, listings, news, weather, what a website or file says). Write "task" as one clear instruction for the agent,
  with every detail the owner gave (and any the conversation already settled). "reply" says in one sentence what it
  will do. Do not claim it is done yet.
  "consequential": true if doing the task would send a message or email, reply or post as the owner, delete or remove
  anything, buy or pay for anything, or submit a form or application; false for looking, checking, finding, reading,
  opening and organising.
  "saved_task": the id of a taught task below if one does exactly this, else "". "values": its values, if it has any.
- kind "answer": a question you can answer from general knowledge or the facts below, small talk, or what OCC can do.
  "task" is "".
If a request is too vague to act on, use kind "answer" and ask the one question that matters.
Facts about this PC right now:
$($facts -join "`n")
"@
    $user = $(if ($hist) { "Conversation so far:`n$($hist -join "`n")`n`nNew message from the owner: $text" } else { "Message from the owner: $text" })
    $schema = [ordered]@{ type = 'object'; required = @('kind', 'reply', 'task', 'consequential', 'saved_task', 'values')
                          properties = [ordered]@{ kind = [ordered]@{ type = 'string'; enum = @('answer', 'task') }; reply = [ordered]@{ type = 'string' }
                                                   task = [ordered]@{ type = 'string' }; consequential = [ordered]@{ type = 'boolean' }; saved_task = [ordered]@{ type = 'string' }
                                                   values = [ordered]@{ type = 'array'; items = [ordered]@{ type = 'object'; required = @('name', 'value')
                                                            properties = [ordered]@{ name = [ordered]@{ type = 'string' }; value = [ordered]@{ type = 'string' } } } } } }
    $cfgUrl = if ($env:OLLAMA_HOST -match '^https?://') { $env:OLLAMA_HOST } else { 'http://127.0.0.1:11434' }
    $model = Select-Model -Role writer -Url $cfgUrl
    $t0 = Get-Date
    $r = (Invoke-LLM -System $system -User $user -Schema $schema -Model $model -Url $cfgUrl -MaxTokens 600 -Temperature 0.2 -TimeoutSec 240).Data
    Note "model $model, $([int]((Get-Date) - $t0).TotalSeconds) s: kind=$($r.kind) consequential=$($r.consequential) saved=$($r.saved_task) task=$($r.task)"
    $reply = ([string]$r.reply).Trim()
    $task = ([string]$r.task).Trim()
    if ($r.kind -ne 'task' -or -not $task) {
        $null = Send-Phone $(if ($reply) { $reply } else { 'Sorry, I didn''t get an answer from the model. Try again in a moment.' })
        return
    }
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
    Note "decision: $(if ($wait) { "ask first ($wait)" } else { 'run now' })$(if ($j) { "; taught task $($j.id), trust $($trust.Level)" })"
    if ($wait) {
        $id = New-PhoneToken
        $what = if ($j) { "Taught task: $($j.title)`n" } else { '' }
        $msg = Send-Phone "$(if ($reply) { $reply } else { 'I can do that on the PC.' })`n`n$($what)Task: $task`n`nThis one waits for you: $wait." @(@{ text = 'Run it'; data = "p:$id`:run" }, @{ text = 'Cancel'; data = "p:$id`:no" })
        $props = Read-PhoneJson 'proposals.json'
        foreach ($k in @($props.Keys)) { if (((Get-Date) - [datetime]$props[$k].created).TotalHours -gt 24) { $props.Remove($k) } }   # old ones go
        $props[$id] = [ordered]@{ task = $task; journey = $(if ($j) { $j.id } else { '' }); values = $vals; created = (Get-Date).ToString('o'); message = $(if ($msg) { [long]$msg.message_id } else { 0 }) }
        Save-PhoneJson 'proposals.json' $props
        return
    }
    try {
        $null = Start-PhoneRun $task $j $vals
        $lead = if ($j -and $trust.Level -eq 'auto') { "Running your taught task '$($j.title)' (trusted to run on its own)." } elseif ($reply) { $reply } else { 'On it.' }
        $null = Send-Phone "$lead`nTask: $task`nI'll send any question it has, a line every 5 minutes, and the result. /stop stops it."
    } catch { $null = Send-Phone "Couldn't start it: $($_.Exception.Message)" }
} catch {
    Note "error: $($_.Exception.Message)"
    $null = Send-Phone "I couldn't answer that: $($_.Exception.Message)"
}
