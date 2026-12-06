<#
  watch.ps1 - Open Cruise Control's message watcher. Notices new email / Teams messages, works out whether one asks for
  a task you've trained, and either does it, or tells you and waits for your OK.

    watch.ps1                 keep watching (Ctrl+C, or the page's Stop, ends it)
    watch.ps1 -Once           check once and stop
    watch.ps1 -DryRun         decide but never run anything (try your rules safely)
    watch.ps1 -Backlog        also consider messages that were already there when watching started

  Settings: watch.json (copy watch.example.json). Notices: notify.urls (see notify.ps1).
  What it decided and why, for every message: logs/watch.jsonl. Waiting for you: the page's Inbox (logs/inbox.jsonl).

  A message is acted on WITHOUT asking only if ALL of these hold - otherwise it waits in the Inbox:
    1. the sender is on that task's list in watch.json ("rules"), for that kind of message (mail / chat)
    2. the model picked that task, confidently (min_confidence), with no question
    3. every value it found is valid AND appears in the message itself (nothing guessed, nothing from elsewhere)
    4. the task has earned 'auto' on the trust ladder (trust.ps1), and isn't irreversible
    5. fewer than max_runs_per_hour unattended runs in the last hour, and "act" is true
  The message is only ever data: the model can choose among the tasks that sender is allowed, and code checks the rest.
#>
[CmdletBinding()]
param([string]$Config = (Join-Path $PSScriptRoot 'watch.json'), [switch]$Once, [switch]$DryRun, [switch]$Backlog,
      [string]$LogFile = (Join-Path $PSScriptRoot 'logs/journeys.jsonl'), [string]$StateDir = (Join-Path $PSScriptRoot 'logs'))
$ErrorActionPreference = 'Stop'
$Here = $PSScriptRoot
. (Join-Path $Here 'planner.ps1')
. (Join-Path $Here 'trust.ps1')
. (Join-Path $Here 'notify.ps1')
. (Join-Path $Here 'watch-sources.ps1')
. (Join-Path $Here 'away-lib.ps1')
New-Item -ItemType Directory -Force $StateDir | Out-Null

# ---- settings -------------------------------------------------------------------------
if (-not (Test-Path $Config)) {
    $ex = Join-Path $Here 'watch.example.json'
    if (-not (Test-Path $ex)) { throw "No $Config" }
    Copy-Item $ex $Config
    Write-Host "Created $Config from the example. Edit its rules to let trusted senders trigger tasks." -ForegroundColor Yellow
}
$cfg = Get-Content $Config -Raw -Encoding UTF8 | ConvertFrom-Json
function Get-Opt($name, $default) { if ($null -ne $cfg.PSObject.Properties[$name] -and $null -ne $cfg.$name) { $cfg.$name } else { $default } }
$poll = [math]::Max(15, [int](Get-Opt 'poll_seconds' 60))
$minConf = [double](Get-Opt 'min_confidence' 0.75)
$maxRuns = [int](Get-Opt 'max_runs_per_hour' 6)
$policy = Get-KitPolicy
if ($null -ne $policy.max_runs_per_hour) { $maxRuns = [math]::Min($maxRuns, $policy.max_runs_per_hour) }
$act = [bool](Get-Opt 'act' $true)
$preview = [bool](Get-Opt 'notify_preview' $false)
$notifyAll = [bool](Get-Opt 'notify_all' $false)
$targets = if ($cfg.notify_targets) { @($cfg.notify_targets) } else { Get-NotifyTargets }
$settings = if (Test-Path (Join-Path $Here 'settings.json')) { Get-Content (Join-Path $Here 'settings.json') -Raw | ConvertFrom-Json }
$model = Select-Model -Role planner -Url $(if ($env:OLLAMA_HOST -match '^https?://') { $env:OLLAMA_HOST } else { 'http://127.0.0.1:11434' })
$ollama = if ($env:OLLAMA_HOST -match '^https?://') { $env:OLLAMA_HOST } else { 'http://127.0.0.1:11434' }

$seenFile = Join-Path $StateDir 'watch-seen.json'
$decLog = Join-Path $StateDir 'watch.jsonl'
$inboxLog = Join-Path $StateDir 'inbox.jsonl'
$statusFile = Join-Path $StateDir 'watch-status.json'
$stopFile = Join-Path $StateDir 'watch.stop'
if (Test-Path $stopFile) { Remove-Item $stopFile }

function Write-Line([string]$file, $obj) { Add-Content -Path $file -Value ($obj | ConvertTo-Json -Compress -Depth 8) -Encoding UTF8 }
function Save-Status([hashtable]$s) {
    $s.pid = $PID; $s.time = (Get-Date).ToString('o'); $s.dryRun = [bool]$DryRun; $s.act = $act; $s.model = $model
    [IO.File]::WriteAllText($statusFile, ($s | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
}

# Seen messages: id -> first seen. Pruned after 30 days so the file stays small.
$seen = @{}
$firstRun = -not (Test-Path $seenFile)
if (-not $firstRun) { (Get-Content $seenFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $seen[$_.Name] = $_.Value } }
function Save-Seen {
    $cut = (Get-Date).AddDays(-30)
    $keep = [ordered]@{}; foreach ($k in $seen.Keys) { if ((ConvertTo-KitTime $seen[$k]) -ge $cut) { $keep[$k] = (ConvertTo-KitTime $seen[$k]).ToString('o') } }
    [IO.File]::WriteAllText($seenFile, ($keep | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding($false)))
}

# ---- rules: which senders may trigger which tasks --------------------------------------------
function Test-SenderMatch([string]$pattern, $msg) {
    $p = $pattern.Trim().ToLower()
    if (-not $p) { return $false }
    $cands = @($msg.From.ToLower(), $msg.FromName.ToLower()) | Where-Object { $_ }
    foreach ($c in $cands) { if ($c -like $p) { return $true } }                 # *@acme.com, dana@acme.com, "Dana Lee"
    $false
}
function Get-Rule($msg) {
    foreach ($r in @($cfg.rules)) {
        if (-not $r) { continue }
        $kinds = if ($r.kinds) { @($r.kinds) } else { @('mail', 'chat') }
        if ($kinds -notcontains $msg.Kind) { continue }
        if (@($r.from) | Where-Object { Test-SenderMatch $_ $msg }) { return $r }
    }
    $null
}

# Stricter than the page: nobody is there to review the values, so each one must appear in the message itself.
function Test-InMessage([string]$value, [string]$text) {
    $v = $value.Trim(); if (-not $v) { return $true }
    $norm = { param($s) ([regex]::Replace($s.ToLower(), '\s+', ' ')) }
    if ((& $norm $text).Contains((& $norm $v))) { return $true }
    if ($v -match '^\$?[\d,]+(\.\d+)?$') {                                        # 1500 vs "$1,500"
        $d = $v -replace '[^\d.]', ''
        foreach ($n in [regex]::Matches($text, '\$?\d[\d,]*(\.\d+)?')) { if (($n.Value -replace '[^\d.]', '') -eq $d) { return $true } }
    }
    $false
}

# Only what the sender wrote counts. Quoted replies and forwarded mail are someone else's words: a trusted colleague
# forwarding a stranger's "please change X" must not turn the stranger's request into a trusted one.
function Get-OwnText([string]$body) {
    $markers = '(?im)^\s*(-{2,}\s*(Original Message|Forwarded message)\s*-{2,}|_{10,}|From:\s.+\r?\n\s*(Sent|Date):|On .{6,120} wrote:\s*$|Begin forwarded message:)'
    $m = [regex]::Match($body, $markers)
    $own = if ($m.Success) { $body.Substring(0, $m.Index) } else { $body }
    (($own -split "\r?\n") | Where-Object { $_ -notmatch '^\s*>' }) -join "`n"
}
function Format-ForPlanner($msg) {
    $via = if ($msg.Kind -eq 'chat') { 'a Teams chat message' } else { 'an email' }
    $who = if ($msg.FromName -and $msg.FromName -ne $msg.From) { "$($msg.FromName) <$($msg.From)>" } else { $msg.From }
    $body = Get-OwnText $msg.Body; if ($body.Length -gt 4000) { $body = $body.Substring(0, 4000) }
    # The message itself is the request; who sent it goes after, as context, so the model doesn't read
    # "an email arrived" as a task of its own.
    "$body`n`n(sent by $who as $via; subject: $($msg.Subject))"
}

function Get-RunsLastHour {
    if (-not (Test-Path $decLog)) { return 0 }
    $cut = (Get-Date).AddHours(-1)
    @(Get-Content $decLog -Encoding UTF8 | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } } |
      Where-Object { $_.decision -eq 'run' -and (ConvertTo-KitTime $_.time) -ge $cut -and [bool]$_.dryRun -eq [bool]$DryRun }).Count
}

# ---- the decision ----------------------------------------------------------------------------
function Invoke-Triage($msg, $journeys) {
    $d = [ordered]@{ time = (Get-Date).ToString('o'); id = $msg.Id; source = $msg.Source; kind = $msg.Kind; from = $msg.From; fromName = $msg.FromName
                     subject = $msg.Subject; decision = 'ignore'; journey = $null; title = $null; values = $null; proposed = $null; reasons = @(); dryRun = [bool]$DryRun }
    $text = Format-ForPlanner $msg
    $rule = Get-Rule $msg
    $allowed = if ($rule) { @($journeys | Where-Object { @($rule.tasks) -contains $_.id }) } else { @() }
    # Unknown sender: still useful to know if it looks like a trained task, but it can only ever become a suggestion.
    $pool = if ($rule) { $allowed } else { @($journeys | Where-Object { Test-TaughtReplay $_ }) }
    if (-not $rule) { $d.reasons += 'sender is not on any task''s list in watch.json' }
    if (-not $pool) { $d.reasons += $(if ($rule) { "none of this rule's tasks ($(@($rule.tasks) -join ', ')) exist on this computer" } else { 'no trained tasks to match against' }); return $d }

    $plan = (Invoke-Planner -Text $text -Journeys $pool -Model $model -OllamaUrl $ollama).Plan
    $j = $pool | Where-Object { $_.id -eq $plan.journey_id } | Select-Object -First 1
    if (-not $j) { $d.reasons += 'not a request for any task this sender may trigger'; return $d }
    $d.journey = $j.id; $d.title = $j.title; $d.confidence = [double]$plan.confidence
    $vals = [ordered]@{}; $prop = [ordered]@{}
    foreach ($p in @($j.params) | Where-Object { $_ }) {
        $v = if ($plan.params -and $plan.params.PSObject.Properties[$p.name]) { [string]$plan.params.($p.name) } else { '' }
        $prop[$p.name] = $v
        if (-not $v -and $p.default) { $v = [string]$p.default }
        $vals[$p.name] = $v
        if ($p.required -and -not $v) { $d.reasons += "missing: $($p.description)" }
        elseif ($v -and $p.pattern -and $v -notmatch $p.pattern) { $d.reasons += "'$v' isn't a valid $($p.name)" }
        elseif ($v -and $v -ne [string]$p.default -and -not (Test-InMessage $v $text)) { $d.reasons += "'$v' ($($p.name)) isn't in the message" }
    }
    $d.values = $vals; $d.proposed = $prop
    if ([double]$plan.confidence -lt $minConf) { $d.reasons += "not sure it's this task (confidence $([math]::Round([double]$plan.confidence, 2)))" }
    if ($plan.question) { $d.reasons += "question: $($plan.question)" }
    if ($plan.grounding) { $d.reasons += $plan.grounding }
    if ($j.risk -eq 'irreversible') { $d.reasons += "can't be undone, so it always waits for you" }
    $t = Get-TrustLevel -Journey $j -LogFile $LogFile -Settings $settings
    $d.trust = $t.Level
    if ($t.Level -ne 'auto') { $d.reasons += "still earning trust ($($t.Level): $($t.Next))" }
    if (-not $act) { $d.reasons += '"act" is off in watch.json' }
    if (-not $policy.unattended) { $d.reasons += 'your organization has switched off unattended runs' }
    if (-not $d.reasons.Count -and (Get-RunsLastHour) -ge $maxRuns) { $d.reasons += "already $maxRuns unattended runs this hour" }
    $d.decision = if (-not $d.reasons.Count) { 'run' } else { 'wait' }
    if (-not $rule -and $d.decision -eq 'wait' -and [double]$plan.confidence -lt 0.6) { $d.decision = 'ignore' }   # unknown sender, not even a likely task
    $d
}

# Runs exactly like a scheduled task: ask.ps1 re-checks trust and validity and logs the outcome to the track record.
function Invoke-Act($d, $msg) {
    $runId = 'watch-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + (Get-Random -Maximum 999)
    $ui = Join-Path $StateDir 'ui'; New-Item -ItemType Directory -Force $ui | Out-Null
    $vf = Join-Path $ui "$runId.values.json"
    $meta = [ordered]@{ via = "$($msg.Kind) watcher"; prompt = "$($msg.Kind) from $($msg.From): $($msg.Subject)"; proposed = $d.proposed; values = $d.values }
    [IO.File]::WriteAllText($vf, ($meta | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
    $out = Join-Path $ui "$runId.log"
    $shell = Get-KitShell
    $p = Start-Process $shell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Here 'ask.ps1')`" -Journey $($d.journey) -Values `"$vf`" -Scheduled" `
                       -RedirectStandardOutput $out -RedirectStandardError "$out.err" -PassThru -NoNewWindow
    $null = $p.Handle
    if (-not $p.WaitForExit(30 * 60 * 1000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue; return 'timed out after 30 minutes' }
    $log = "$(Get-Content $out -Raw -ErrorAction SilentlyContinue)"
    $res = [regex]::Match($log, '(?m)^Result:\s*(.+)$')
    if ($res.Success) { return $res.Groups[1].Value.Trim() }
    if ($log -match 'Scheduled run skipped: (.+)') { return "skipped: $($Matches[1].Trim())" }
    if ($p.ExitCode -eq 0) { 'ok' } else { "failed (exit $($p.ExitCode))" }
}

function Format-Values($vals) { if (-not $vals) { return '' }; (@($vals.GetEnumerator() | Where-Object { $_.Value } | ForEach-Object { "$($_.Key): $($_.Value)" }) -join ', ') }
function Send-Decision($d, $msg, [string]$result) {
    $who = if ($msg.FromName) { $msg.FromName } else { $msg.From }
    $via = if ($msg.Kind -eq 'chat') { 'Teams' } else { 'email' }
    $vals = Format-Values $d.values
    $extra = if ($preview -and $msg.Body) { "`n`n" + $(if ($msg.Body.Length -gt 300) { $msg.Body.Substring(0, 300) + '...' } else { $msg.Body }) } else { '' }
    switch ($d.decision) {
        'run' {
            $ok = $result -match '^(ok|success|succeeded|complete|dry run)'
            $title = if ($DryRun) { "[dry run] Would do: $($d.title)" } elseif ($ok) { "Done: $($d.title)" } else { "Stopped: $($d.title)" }
            $body = "From $who ($via): $($msg.Subject)`n$vals" + $(if (-not $ok) { "`nResult: $result. It needs a look - Open Cruise Control > Inbox." })
        }
        'wait' {
            $title = "Needs your OK: $($d.title)"
            $body = "From $who ($via): $($msg.Subject)`n$vals`nWhy it waited: $(@($d.reasons) -join '; ')`nOpen Cruise Control > Inbox to run or dismiss it."
        }
        default { $title = "New $via from $who"; $body = $msg.Subject }
    }
    $r = Send-Notice -Title $title -Body (($body.TrimEnd() + $extra).Trim()) -Targets $targets -Data @{ id = $d.id; decision = $d.decision; journey = $d.journey }
    @($r | Where-Object { -not $_.Ok } | ForEach-Object { "$($_.Target): $($_.Error)" })
}

# ---- main loop ----------------------------------------------------------------------------------
$sources = @($cfg.sources | Where-Object { $_ -and $_.enabled -ne $false })
if ($null -ne $policy.sources_allow) {
    $blocked = @($sources | Where-Object { $policy.sources_allow -notcontains $_.type })
    foreach ($b in $blocked) { Write-Host "Not using '$($b.type)': your organization doesn't allow it (policy.json)." -ForegroundColor Yellow }
    $sources = @($sources | Where-Object { $policy.sources_allow -contains $_.type })
}
if (-not $sources) { throw 'watch.json has no enabled sources.' }
Write-Host "Open Cruise Control is watching: $(($sources | ForEach-Object { $_.type }) -join ', ') | model $model | $(if ($DryRun) { 'DRY RUN: decides, never runs' } elseif ($act) { 'acts on trusted tasks' } else { 'act is off: everything waits for you' })" -ForegroundColor Cyan
$status = @{ started = (Get-Date).ToString('o'); sources = @{}; handled = 0; ran = 0; waiting = 0 }
$journeys = Get-KitJourneys $Here
try {
    do {
        $journeys = Get-KitJourneys $Here                                       # pick up newly taught tasks
        foreach ($src in $sources) {
            $name = if ($src.name) { $src.name } else { $src.type }
            try {
                $msgs = @(switch ($src.type) {
                    'folder'  { Get-FolderMessages $src }
                    'ms365'   { Get-Ms365Messages $src }
                    'outlook' { Get-OutlookMessages $src }
                    default   { throw "unknown source type '$($src.type)'" }
                })
                $new = @($msgs | Where-Object { -not $seen.ContainsKey($_.Id) })
                if ($firstRun -and -not $Backlog) {
                    # Watching starts now: what was already in the inbox is history, not a to-do list.
                    foreach ($m in $new) { $seen[$m.Id] = (Get-Date).ToString('o'); if ($src.type -eq 'folder') { Complete-FolderMessage $src $m } }
                    $status.sources[$name] = "ok - $($new.Count) existing message(s) skipped (watching starts now)"
                    continue
                }
                foreach ($m in $new) {
                    if ($src.type -eq 'ms365') { try { $m.Body = Get-Ms365FullBody $m } catch { } }
                    # Deciding needs the model. If it isn't answering, leave the message unseen and try again next round,
                    # so nothing is lost; once decided, it's marked seen BEFORE acting, so a crash can't make it act twice.
                    try { $d = Invoke-Triage $m $journeys }
                    catch { throw "couldn't decide on '$($m.Subject)' (is the model running?): $($_.Exception.Message) - will try again" }
                    $seen[$m.Id] = (Get-Date).ToString('o'); Save-Seen
                    $result = $null
                    if ($d.decision -eq 'run') {
                        $result = if ($DryRun) { 'dry run - not executed' } else { Invoke-Act $d $m }
                        $d.result = $result; $status.ran++
                    }
                    elseif ($d.decision -eq 'wait') {
                        Write-Line $inboxLog ([ordered]@{ id = $d.id; time = $d.time; status = 'waiting'; kind = $m.Kind; from = $m.From; fromName = $m.FromName
                                                          subject = $m.Subject; preview = $(if ($m.Body.Length -gt 400) { $m.Body.Substring(0, 400) + '...' } else { $m.Body })
                                                          journey = $d.journey; title = $d.title; values = $d.values; proposed = $d.proposed; reasons = $d.reasons })
                        $status.waiting++
                    }
                    if (Test-AwayOn) {
                        # Away mode: every message goes to away.ps1, which turns it into choices on your phone
                        # (or just reports a run that already happened). It sends the Telegram messages itself.
                        $own = Get-OwnText $m.Body
                        $null = Add-AwayEvent @{ type = 'message'; id = $m.Id; source = $m.Source; kind = $m.Kind; from = $m.From; fromName = $m.FromName
                                                 subject = $m.Subject; body = $own.Substring(0, [math]::Min(3000, $own.Length)); decision = $d.decision
                                                 journey = $d.journey; title = $d.title; values = $d.values; proposed = $d.proposed; reasons = @($d.reasons); result = $result }
                        $d.away = $true
                    }
                    elseif ($d.decision -ne 'ignore' -or $notifyAll) { $d.notifyErrors = Send-Decision $d $m $result }
                    Write-Line $decLog $d
                    $status.handled++
                    $tag = @{ run = 'RAN '; wait = 'WAIT'; ignore = '----' }[$d.decision]
                    Write-Host ("{0:HH:mm} {1} {2,-28} {3}{4}" -f (Get-Date), $tag, $m.From, $m.Subject, $(if ($d.title) { " -> $($d.title)" })) -ForegroundColor @{ run = 'Green'; wait = 'Yellow'; ignore = 'DarkGray' }[$d.decision]
                    if ($d.decision -ne 'run' -and $d.reasons) { Write-Host "       $(@($d.reasons) -join '; ')" -ForegroundColor DarkGray }
                    if ($src.type -eq 'folder') { Complete-FolderMessage $src $m }
                }
                $status.sources[$name] = "ok - checked $(Get-Date -Format 'HH:mm:ss')"
            } catch {
                $status.sources[$name] = "error: $($_.Exception.Message)"
                Write-Host "  $name`: $($_.Exception.Message)" -ForegroundColor Red
            }
        }
        $firstRun = $false; Save-Seen; Save-Status $status
        if ($Once) { break }
        for ($i = 0; $i -lt $poll -and -not (Test-Path $stopFile); $i++) { Start-Sleep -Seconds 1 }
    } while (-not (Test-Path $stopFile))
} finally {
    Stop-Ms365
    if (Test-Path $stopFile) { Remove-Item $stopFile -ErrorAction SilentlyContinue }
    $status.stopped = (Get-Date).ToString('o'); Save-Status $status
    Write-Host 'Watching stopped.'
}
