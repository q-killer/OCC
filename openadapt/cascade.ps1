# cascade.ps1 - the planner ladder: a tiny router first, bigger models only when code checks say the answer isn't good enough.
#
#   step 0  embedding router (qwen3-embedding:0.6b): ranks the tasks by meaning in milliseconds, any PC
#   step 1+ the ladder of planners, smallest first (default lfm3:1.7b -> gemma4:e4b -> gemma4:12b)
#
# A plan from a step is accepted only if ALL of these hold (checked in code, never by asking the model):
#   - it parsed, every required value is present and matches its pattern, no grounding problem, no question back
#   - its task is among the router's top candidates (two very different methods agree)
#   - 'none' is accepted early only when the router also found nothing close
#   - the task isn't marked "tier": "heavy" (code, documents...) and its track record doesn't say small models get it wrong
# Otherwise the next step up tries. The top step's answer is used as it is (ask.ps1 still shows you the plan).
#
# Configure in models.json (all optional):
#   "planner": "cascade",
#   "ladder":  ["lfm3:1.7b", "gemma4:e4b", { "model": "gemma4:12b", "url": "http://my-pc:11434" }],
#   "router":  { "model": "qwen3-embedding:0.6b", "top": 3, "none_below": 0.40, "examples_per_task": 20 }
#
# Example requests (the idea behind aurelio-labs/semantic-router): a task is scored by the closest of its own card
# and the requests that really led to it, so the way YOU ask for things teaches the router. Examples are:
#   - "examples": ["...", "..."] in a task's journey.json (optional, written by hand)
#   - requests you typed (console or page) whose plan you approved and that then ran OK, newest first, at most
#     examples_per_task per task. Message-watcher runs and scheduled runs never count: someone else wrote that text.
#     A request you later marked "wrong task" stops counting for that task.
# compare-models.ps1 sets OCC_ROUTER_HOLDOUT=1 so a test never matches its own logged request (no marking its own homework).

function Get-CascadeConfig {
    $cfg = [pscustomobject]@{ ladder = @('lfm3:1.7b', 'gemma4:e4b', 'gemma4:12b'); router = [pscustomobject]@{ model = 'qwen3-embedding:0.6b'; top = 3; none_below = 0.40 } }
    $f = Join-Path $PSScriptRoot 'models.json'
    if (Test-Path $f) {
        $j = Get-Content $f -Raw | ConvertFrom-Json
        if ($j.ladder) { $cfg.ladder = @($j.ladder) }
        if ($j.router) { foreach ($p in $j.router.PSObject.Properties) { $cfg.router | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value -Force } }
    }
    $cfg
}

function Get-Embeddings([string[]]$Texts, [string]$Model, [string]$Url) {
    $body = @{ model = $Model; input = @($Texts) } | ConvertTo-Json -Depth 4
    $r = Invoke-RestMethod -Method Post "$Url/api/embed" -ContentType 'application/json' -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 60
    , @($r.embeddings)                      # the comma keeps a list of vectors a list, even with one item
}
function Get-Cosine($a, $b) {
    $dot = 0.0; $na = 0.0; $nb = 0.0
    for ($i = 0; $i -lt $a.Count; $i++) { $x = [double]$a[$i]; $y = [double]$b[$i]; $dot += $x * $y; $na += $x * $x; $nb += $y * $y }
    if ($na -eq 0 -or $nb -eq 0) { return 0 }
    $dot / ([math]::Sqrt($na) * [math]::Sqrt($nb))
}

function Get-RouterExamples($Journeys, [int]$PerTask = 20) {
    $ids = @($Journeys | ForEach-Object { $_.id })
    $ex = @{}; foreach ($id in $ids) { $ex[$id] = [Collections.Generic.List[string]]::new() }
    $add = { param($id, $t) $t = ([string]$t).Trim(); if ($t -and $ex.ContainsKey($id) -and -not $ex[$id].Contains($t)) { $ex[$id].Add($t) } }
    $logged = [ordered]@{}                                      # prompt -> its latest entry, oldest first
    if (Get-Command Get-LogEntries -ErrorAction SilentlyContinue) {
        foreach ($e in Get-LogEntries (Join-Path $PSScriptRoot 'logs\journeys.jsonl')) {
            if (-not $e.prompt -or -not $e.journey) { continue }
            $how = [string]$e.planner
            if ($how -eq 'fixed' -or $how -match 'via [^)]*(watcher|from a message)') { continue }
            $k = ([string]$e.prompt).Trim().ToLower()
            if ($logged.Contains($k)) { $logged.Remove($k) }
            $logged[$k] = $e
        }
    }
    $recent = @($logged.Values); [array]::Reverse($recent)
    foreach ($e in $recent) {
        if ((Get-OutcomeClass $e) -ne 'ok' -or $ex[[string]$e.journey].Count -ge $PerTask) { continue }
        & $add ([string]$e.journey) (Split-Pasted ([string]$e.prompt)).Text
    }
    foreach ($j in $Journeys) { foreach ($t in @($j.examples) | Where-Object { $_ }) { & $add $j.id $t } }
    $ex
}

# Vectors (task cards and example requests) are cached in logs\cache by the text's hash: only new text is embedded.
function Get-TaskVectors($Journeys, [string]$Model, [string]$Url) {
    $dir = Join-Path $PSScriptRoot 'logs\cache'; New-Item -ItemType Directory -Force $dir | Out-Null
    $file = Join-Path $dir ("router-" + ($Model -replace '[^\w.-]', '_') + '.json')
    $cache = @{}
    if (Test-Path $file) { (Get-Content $file -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $cache[$_.Name] = $_.Value } }
    $sha = [Security.Cryptography.SHA256]::Create()
    $want = @{}; $todo = @()
    foreach ($j in $Journeys) {
        $doc = "$($j.title). $($j.description) Keywords: $(@($j.keywords) -join ', ')"
        $h = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($doc))) -replace '-', ''
        $want[$j.id] = $h
        if (-not $cache.ContainsKey($j.id) -or $cache[$j.id].hash -ne $h) { $todo += [pscustomobject]@{ id = $j.id; doc = $doc; hash = $h } }
    }
    $cfgN = 20; try { $n = (Get-CascadeConfig).router.examples_per_task; if ($null -ne $n) { $cfgN = [int]$n } } catch { }
    $examples = if ($cfgN -gt 0) { Get-RouterExamples $Journeys $cfgN } else { @{} }
    $exKeys = @{}                                                # task id -> @(cache keys of its examples)
    foreach ($id in @($examples.Keys)) {
        $exKeys[$id] = @(foreach ($t in $examples[$id]) {
            $h = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($t))) -replace '-', ''
            $k = "ex:$h"; $want[$k] = $h
            if (-not $cache.ContainsKey($k)) { $todo += [pscustomobject]@{ id = $k; doc = $t; hash = $h } }
            [pscustomobject]@{ Key = $k; Text = $t }
        })
    }
    if ($todo) {
        $docs = @($todo | ForEach-Object { if ($_.id -like 'ex:*') { "Instruct: Given a user's request, find the automation task that does it`nQuery: $($_.doc)" } else { $_.doc } })
        $vecs = [Collections.Generic.List[object]]::new()
        for ($b = 0; $b -lt $docs.Count; $b += 32) {                 # in batches, so a long history can't time out one call
            $batch = Get-Embeddings @($docs[$b..([math]::Min($b + 31, $docs.Count - 1))]) $Model $Url
            foreach ($v in $batch) { $vecs.Add($v) }
        }
        if ($vecs.Count -ne $todo.Count) { throw "The embedding model returned $($vecs.Count) vectors for $($todo.Count) texts." }
        for ($i = 0; $i -lt $todo.Count; $i++) { $cache[$todo[$i].id] = [pscustomobject]@{ hash = $todo[$i].hash; vec = @($vecs[$i]) } }
        # Keep every entry: callers sometimes pass only a shortlist of tasks, and the rest must not be re-embedded next time.
        $out = [ordered]@{}; foreach ($k in $cache.Keys) { $out[$k] = $cache[$k] }
        $out | ConvertTo-Json -Depth 4 -Compress | Set-Content -Encoding UTF8 $file
    }
    $res = @{}
    foreach ($j in $Journeys) {
        $res[$j.id] = [pscustomobject]@{ Card = @($cache[$j.id].vec)
            Examples = @(foreach ($e in @($exKeys[$j.id]) | Where-Object { $_ }) { [pscustomobject]@{ Text = $e.Text; Vec = @($cache[$e.Key].vec) } }) }
    }
    $res
}

function Invoke-Router([string]$Text, $Journeys, $Cfg, [string]$Url) {
    $vectors = Get-TaskVectors $Journeys $Cfg.router.model $Url
    # qwen3-embedding works best when the query says what it is looking for.
    $q = (Get-Embeddings @("Instruct: Given a user's request, find the automation task that does it`nQuery: $Text") $Cfg.router.model $Url)[0]
    $holdOut = $env:OCC_ROUTER_HOLDOUT -eq '1'
    $self = $Text.Trim().ToLower()
    @($Journeys | ForEach-Object {
        $v = $vectors[$_.id]
        $best = Get-Cosine $q $v.Card; $via = 'card'
        foreach ($e in $v.Examples) {
            if ($holdOut -and $e.Text.Trim().ToLower() -eq $self) { continue }
            $c = Get-Cosine $q $e.Vec
            if ($c -gt $best) { $best = $c; $via = "example: $($e.Text)" }
        }
        [pscustomobject]@{ id = $_.id; score = [math]::Round($best, 3); via = $via }
    } | Sort-Object score -Descending)
}

function Test-PlanAccept($plan, $Journeys, $ranked, $Cfg, [double]$MinConfidence, [bool]$last) {
    $top = @($ranked | Select-Object -First ([int]$Cfg.router.top) | ForEach-Object id)
    if (-not $plan) { return 'no plan' }
    if ($plan.journey_id -eq 'none') {
        if ($ranked[0].score -lt [double]$Cfg.router.none_below) { return $null }
        return "said none, but the router found '$($ranked[0].id)' ($($ranked[0].score))"
    }
    $j = $Journeys | Where-Object { $_.id -eq $plan.journey_id } | Select-Object -First 1
    if (-not $j) { return 'unknown task' }
    if ([double]$plan.confidence -lt $MinConfidence) { return "low confidence ($($plan.confidence))" }
    if ($plan.journey_id -notin $top) { return "router disagrees (its top: $($top -join ', '))" }
    if ($plan.question) { return 'asked a question' }
    if ($plan.grounding) { return "grounding: $($plan.grounding)" }
    foreach ($p in @($j.params) | Where-Object { $_ }) {
        $v = if ($plan.params -and $plan.params.PSObject.Properties[$p.name]) { [string]$plan.params.($p.name) } else { '' }
        if ($p.required -and -not $v -and -not $p.default) { return "missing $($p.name)" }
        if ($v -and $p.pattern -and $v -notmatch $p.pattern) { return "$($p.name) doesn't fit its pattern" }
    }
    $null
}

function Invoke-Cascade {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][object[]]$Journeys,
        [string]$OllamaUrl = 'http://127.0.0.1:11434',
        [double]$MinConfidence = 0.6,
        [int]$TimeoutSec = 180
    )
    $cfg = Get-CascadeConfig
    $installed = @(); try { $installed = @((Invoke-RestMethod "$OllamaUrl/api/tags" -TimeoutSec 5).models.name) } catch { }
    $has = { param($n, $list) $list | Where-Object { $_ -eq $n -or $_ -eq "${n}:latest" } | Select-Object -First 1 }

    # The ladder, keeping only models that are actually reachable (a remote step is skipped if that PC is off).
    $steps = @(foreach ($e in $cfg.ladder) {
        $name = if ($e -is [string]) { $e } else { [string]$e.model }
        $url = if ($e -is [string] -or -not $e.url) { $OllamaUrl } else { [string]$e.url }
        $list = if ($url -eq $OllamaUrl) { $installed } else { try { @((Invoke-RestMethod "$url/api/tags" -TimeoutSec 3).models.name) } catch { @() } }
        $hit = & $has $name $list
        if ($hit) { [pscustomobject]@{ Model = $hit; Url = $url } }
    })
    if (-not $steps) { throw "None of the cascade's models are installed: $(@($cfg.ladder | ForEach-Object { if ($_ -is [string]) { $_ } else { $_.model } }) -join ', ')" }

    $masked = (Split-Pasted $Text).Text
    $trace = [Collections.Generic.List[object]]::new()
    $t0 = Get-Date
    $ranked = $null
    if (& $has $cfg.router.model $installed) {
        try { $ranked = Invoke-Router $masked $Journeys $cfg $OllamaUrl } catch { $trace.Add([pscustomobject]@{ Step = 'router'; Result = "failed: $($_.Exception.Message)" }) }
    } else { $trace.Add([pscustomobject]@{ Step = 'router'; Result = "skipped ($($cfg.router.model) not installed)" }) }
    if ($ranked) { $trace.Add([pscustomobject]@{ Step = 'router'; Result = (($ranked | Select-Object -First 3 | ForEach-Object { "$($_.id) $($_.score)" }) -join ', ') }) }
    if (-not $ranked) { $ranked = @($Journeys | ForEach-Object { [pscustomobject]@{ id = $_.id; score = 1 } }) }   # no router: accept on checks alone

    # Jump straight to the top for heavy tasks, or tasks whose record says small models get them wrong.
    $start = 0
    $lead = $Journeys | Where-Object { $_.id -eq $ranked[0].id } | Select-Object -First 1
    if ($lead.tier -eq 'heavy') { $start = $steps.Count - 1; $trace.Add([pscustomobject]@{ Step = 'skip'; Result = "'$($lead.id)' is a heavy task" }) }
    elseif (Get-Command Get-TaskRecord -ErrorAction SilentlyContinue) {
        $rec = Get-TaskRecord -JourneyId $ranked[0].id -LogFile (Join-Path $PSScriptRoot 'logs\journeys.jsonl')
        if ($rec.Proposed -ge 5 -and $rec.FirstTryRate -lt 0.7) { $start = $steps.Count - 1; $trace.Add([pscustomobject]@{ Step = 'skip'; Result = "'$($lead.id)' is right first time only $([int](100 * $rec.FirstTryRate))% - using the top model" }) }
    }

    # Small steps see only the router's top 5 tasks (a shorter, easier choice); the top step sees them all.
    $short = @($ranked | Select-Object -First 5 | ForEach-Object { $id = $_.id; $Journeys | Where-Object id -eq $id })
    $result = $null; $load = 0
    for ($i = $start; $i -lt $steps.Count; $i++) {
        $s = $steps[$i]; $last = $i -eq $steps.Count - 1
        $cat = if ($last) { $Journeys } else { $short }
        try {
            $r = Invoke-Planner -Text $Text -Journeys $cat -Model $s.Model -OllamaUrl $s.Url -TimeoutSec $TimeoutSec
            $load += $r.Stats.LoadSec
            $why = Test-PlanAccept $r.Plan $Journeys $ranked $cfg $MinConfidence $last
        } catch { $r = $null; $why = "error: $($_.Exception.Message)" }
        $trace.Add([pscustomobject]@{ Step = $s.Model; Result = $(if ($r) { "$($r.Plan.journey_id) @ $([math]::Round([double]$r.Plan.confidence, 2))" } else { '-' }) + $(if ($why) { " - escalate: $why" } else { ' - accepted' }) })
        if ($r) { $result = $r }
        if (-not $why) { break }
    }
    if (-not $result) { throw "Every cascade step failed: $(($trace | ForEach-Object { "$($_.Step): $($_.Result)" }) -join ' | ')" }
    $result | Add-Member -NotePropertyName Trace -NotePropertyValue $trace.ToArray() -Force
    $result.Stats = [pscustomobject]@{ LoadSec = $load; TotalSec = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1); TokPerSec = $result.Stats.TokPerSec }
    $result.Model = "cascade:$($result.Model)"
    $result
}

# Router alone, for tuning: top task (or none below the threshold), no values. compare-models.ps1 -Models router
function Invoke-RouterOnly([string]$Text, $Journeys, [string]$OllamaUrl = 'http://127.0.0.1:11434') {
    $cfg = Get-CascadeConfig
    $t0 = Get-Date
    $ranked = Invoke-Router (Split-Pasted $Text).Text $Journeys $cfg $OllamaUrl
    $id = if ($ranked[0].score -ge [double]$cfg.router.none_below) { $ranked[0].id } else { 'none' }
    [pscustomobject]@{
        Plan  = [pscustomobject]@{ journey_id = $id; confidence = 1; params = [pscustomobject]@{ top3 = (($ranked | Select-Object -First 3 | ForEach-Object { "$($_.id) $($_.score)" }) -join ', '); matched = $ranked[0].via }; reason = ''; question = '' }
        Stats = [pscustomobject]@{ LoadSec = 0; TotalSec = [math]::Round(((Get-Date) - $t0).TotalSeconds, 2); TokPerSec = 0 }
        Model = 'router'
    }
}
