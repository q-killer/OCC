# stats.ps1 - what the log says about how well each task works, and tests harvested from real use.
# Everything is computed from logs\journeys.jsonl each time (nothing extra is stored), so it's always current.
#   Get-TaskRecord   -JourneyId x   one task's track record (shown in every plan)
#   Get-TaskStats                   every task + per-model confidence check
#   Get-HarvestedTests -Journeys    test cases for compare-models.ps1 -Suite real

# Log times are ISO strings. PowerShell 7 turns them into dates when reading JSON and 5.1 doesn't; this gives a date either way.
function ConvertTo-KitTime($t) {
    if ($t -is [datetime]) { return $t }
    if (-not $t) { return [datetime]::MinValue }
    try { [DateTimeOffset]::Parse([string]$t, [Globalization.CultureInfo]::InvariantCulture).LocalDateTime } catch { [datetime]::MinValue }
}

function Get-LogEntries([string]$LogFile) {
    if (-not $LogFile -or -not (Test-Path $LogFile)) { return @() }
    @(Get-Content $LogFile -Encoding UTF8 | ForEach-Object { if ($_.Trim()) { try { $_ | ConvertFrom-Json } catch { } } })
}

# ok / failed for runs; declined / unsure / cancelled for the rest.
function Get-OutcomeClass($e) {
    $o = [string]$e.outcome
    if ($o -eq 'declined') { return 'declined' }
    if ($o -eq 'unsure') { return 'unsure' }
    if ($o -like 'cancelled*') { return 'cancelled' }
    if ($e.PSObject.Properties['run'] -or $o -match '^(ok|failed|error)') {
        if ($o -match '^(ok|success|succeeded|complete|completed)$') { return 'ok' }
        return 'failed'
    }
    'other'
}
function Get-EditCount($e) { if ($e.edits) { @($e.edits.PSObject.Properties).Count } else { 0 } }

function Get-TaskRecord {
    param([Parameter(Mandatory)][string]$JourneyId, [string]$LogFile, [object[]]$Entries)
    if (-not $Entries) { $Entries = Get-LogEntries $LogFile }
    $mine = @($Entries | Where-Object { $_.journey -eq $JourneyId -and (Get-OutcomeClass $_) -ne 'unsure' })
    if (-not $mine.Count) { return [pscustomobject]@{ JourneyId = $JourneyId; Proposed = 0; Line = 'new task - no history yet' } }
    $cls = @($mine | ForEach-Object { Get-OutcomeClass $_ })
    $ok = @($cls | Where-Object { $_ -eq 'ok' }).Count
    $failed = @($cls | Where-Object { $_ -eq 'failed' }).Count
    $wrong = @($mine | Where-Object { $_.reason -eq 'wrong task' }).Count
    $edited = @($mine | Where-Object { (Get-EditCount $_) -gt 0 }).Count
    # Clean streak: newest first, approved and run OK with no values changed. "Not now" declines don't count either way.
    $streak = 0
    foreach ($e in ($mine | Sort-Object { ConvertTo-KitTime $_.time } -Descending)) {
        $c = Get-OutcomeClass $e
        if ($c -eq 'declined' -and $e.reason -ne 'wrong task' -and -not (Get-EditCount $e)) { continue }
        if ($c -eq 'ok' -and -not (Get-EditCount $e)) { $streak++ } else { break }
    }
    $ran = $ok + $failed
    $line = "$($mine.Count) proposed, $ran run ($ok ok$(if ($failed) { ", $failed failed" }))"
    if ($edited) { $line += "; you changed values $edited time(s)" }
    if ($wrong) { $line += "; wrong task $wrong time(s)" }
    $line += "; last $streak clean in a row"
    [pscustomobject]@{ JourneyId = $JourneyId; Proposed = $mine.Count; Ran = $ran; Ok = $ok; Failed = $failed
                       Edited = $edited; WrongTask = $wrong; CleanStreak = $streak
                       SuccessRate = $(if ($ran) { [math]::Round($ok / $ran, 2) } else { $null })
                       FirstTryRate = $(if ($mine.Count) { [math]::Round(@($mine | Where-Object { (Get-OutcomeClass $_) -eq 'ok' -and -not (Get-EditCount $_) }).Count / $mine.Count, 2) } else { $null })
                       Line = $line }
}

function Get-TaskStats {
    param([string]$LogFile, [object[]]$Journeys)
    $entries = Get-LogEntries $LogFile
    $ids = @(@($Journeys | ForEach-Object { $_.id }) + @($entries | ForEach-Object { $_.journey }) | Where-Object { $_ } | Sort-Object -Unique)
    $tasks = @(foreach ($id in $ids) { Get-TaskRecord -JourneyId $id -Entries $entries })

    # Which values do you correct most? A value corrected often means its description (or the model) needs work.
    $hot = @($entries | Where-Object { Get-EditCount $_ } | ForEach-Object { $e = $_; $e.edits.PSObject.Properties | ForEach-Object {
                 [pscustomobject]@{ Task = $e.journey; Value = $_.Name; From = $_.Value.from; To = $_.Value.to } } } |
             Group-Object Task, Value | Sort-Object Count -Descending |
             ForEach-Object { [pscustomobject]@{ Task = $_.Group[0].Task; Value = $_.Group[0].Value; Times = $_.Count
                                                Example = "'$($_.Group[-1].From)' -> '$($_.Group[-1].To)'" } })

    # Is the model's confidence worth anything? Compare its average when you approved as-is vs when it was wrong.
    $models = @($entries | Where-Object { $_.model -and $null -ne $_.confidence -and $_.planner -like 'local model*' } | Group-Object model | ForEach-Object {
        $good = @($_.Group | Where-Object { (Get-OutcomeClass $_) -eq 'ok' -and -not (Get-EditCount $_) })
        $bad  = @($_.Group | Where-Object { $_.reason -eq 'wrong task' -or (Get-EditCount $_) -or (Get-OutcomeClass $_) -eq 'failed' })
        $avg = { param($g) if ($g.Count) { [math]::Round(($g | ForEach-Object { [double]$_.confidence } | Measure-Object -Average).Average, 2) } else { $null } }
        $ga = & $avg $good; $ba = & $avg $bad
        [pscustomobject]@{ Model = $_.Name; Plans = $_.Count; RightAsIs = $good.Count; Wrong = $bad.Count
                           ConfWhenRight = $ga; ConfWhenWrong = $ba
                           Verdict = $(if ($null -eq $ga -or $null -eq $ba -or ($good.Count + $bad.Count) -lt 8) { 'not enough data yet' }
                                       elseif ($ga - $ba -ge 0.15) { 'confidence is informative' }
                                       else { "confidence doesn't separate right from wrong - ignore it" }) }
    })
    [pscustomobject]@{ Tasks = $tasks; HotValues = $hot; Models = $models; Entries = $entries.Count }
}

# Real requests become tests. Latest outcome per request wins.
#   ran OK            -> must pick that task; values you changed or that are numbers/choices/URLs must match exactly,
#                        free text must contain the same key words
#   declined, values fixed (not 'wrong task') -> same, for the values you fixed
#   'wrong task'      -> must NOT confidently pick that task again
function Get-HarvestedTests {
    param([string]$LogFile, [object[]]$Journeys, [double]$MinConfidence = 0.6)
    $entries = Get-LogEntries $LogFile | Where-Object { $_.prompt -and $_.journey }
    $latest = @{}
    foreach ($e in ($entries | Sort-Object { ConvertTo-KitTime $_.time })) { $latest[([string]$e.prompt).Trim().ToLower()] = $e }
    $lit = { param($s) "'" + ([string]$s -replace "'", "''") + "'" }
    foreach ($e in $latest.Values) {
        $c = Get-OutcomeClass $e
        $jdef = $Journeys | Where-Object { $_.id -eq $e.journey } | Select-Object -First 1
        if (-not $jdef) { continue }
        $name = "real: $(([string]$e.prompt).Substring(0, [math]::Min(28, ([string]$e.prompt).Length)))"
        if ($e.reason -eq 'wrong task') {
            @{ Name = $name; Text = [string]$e.prompt; Expect = 'any'; Suite = 'real'; Checks = [ordered]@{}
               Route = [scriptblock]::Create("param(`$p, `$conf) -not (`$p.journey_id -eq $(& $lit $e.journey) -and `$conf -ge $MinConfidence)") }
            continue
        }
        $edited = @(if ($e.edits) { $e.edits.PSObject.Properties.Name })
        if ($c -ne 'ok' -and -not $edited.Count) { continue }
        $checks = [ordered]@{}
        foreach ($p in @($jdef.params) | Where-Object { $_ }) {
            $n = $p.name
            if (-not $e.params -or -not $e.params.PSObject.Properties[$n]) { continue }
            $v = [string]$e.params.$n
            if ($c -ne 'ok' -and $n -notin $edited) { continue }             # declined: only the values you fixed are known-good
            if (-not $v) { if ($n -in $edited) { $checks["$n blank"] = [scriptblock]::Create("param(`$p) -not (P `$p $(& $lit $n))") }; continue }
            if ($p.default -and $v -eq [string]$p.default -and $n -notin $edited) { continue }   # default filled in by code, not the model
            $exact = $n -in $edited -or $v -match '^-?[\d.]+$' -or $p.pattern -match '^\^\(' -or $v -match '^https?://'
            if ($exact) {
                $checks["$n = $v"] = [scriptblock]::Create(
                    "param(`$p) `$m = P `$p $(& $lit $n); if ('$($v -replace "'", "''")' -match '^-?[\d.]+$' -and `$m -match '^-?[\d.]+$') { [double]`$m -eq [double]'$($v -replace "'", "''")' } else { `$m.Trim() -eq $(& $lit $v) }")
            } else {
                $words = @(($v.ToLower() -split '[^a-z0-9]+') | Where-Object { $_.Length -ge 3 } | ForEach-Object { if ($_.Length -gt 5) { $_.Substring(0, 5) } else { $_ } })
                if (-not $words) { continue }
                $arr = '@(' + (($words | ForEach-Object { & $lit $_ }) -join ',') + ')'
                $checks["$n ~ $v"] = [scriptblock]::Create("param(`$p) `$m = (P `$p $(& $lit $n)).ToLower(); -not ($arr | Where-Object { -not `$m.Contains(`$_) })")
            }
        }
        @{ Name = $name; Text = [string]$e.prompt; Expect = [string]$e.journey; Suite = 'real'; Checks = $checks }
    }
}
