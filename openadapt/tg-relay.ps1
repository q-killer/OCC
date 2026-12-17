# tg-relay.ps1 - passes one agent run's questions to Telegram as buttons, and its result when it ends. Written by Claude.
# Started hidden by Start-PhoneRun (tg-phone.ps1) next to the run. It reads the run's events.jsonl; the answers come back
# through tg-doorman.ps1, which writes them to the run's inbox.jsonl (the same file the page answers through), so a
# question answered on the page is fine too: its buttons go away. Ends when the run ends.
#   -RunDir  logs\agent\<run>
param([Parameter(Mandatory)][string]$RunDir)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'tg-phone.ps1')
$ev = Join-Path $RunDir 'events.jsonl'
$seen = 0; $open = @{}      # question id -> phone token
$t0 = Get-Date; $lastNews = Get-Date; $lastStep = ''
$task = try { (((Read-SharedText (Join-Path $RunDir 'request.txt')) -split "`r?`n`r?`nBACKGROUND \(")[0] -replace '\s+', ' ').Trim() } catch { 'the task' }
$asked = @{}                # question id -> when it was asked, and whether we reminded
function Clip([string]$s, [int]$max) {                          # trim to <= $max at a word boundary with an ellipsis, never mid-word
    if (-not $s -or $s.Length -le $max) { return $s }
    $cut = $s.Substring(0, $max); $sp = $cut.LastIndexOf(' ')
    if ($sp -gt [int]($max * 0.6)) { $cut = $cut.Substring(0, $sp) }
    return $cut.TrimEnd() + '...'
}
function Save-RunResult([string]$Outcome, [string]$Text) {   # for the next message and the next run (Get-PhoneBackground)
    $runs = Read-PhoneJson 'runs.json'; $k = Split-Path $RunDir -Leaf
    if (-not $runs.Contains($k)) { $runs[$k] = [ordered]@{ dir = $RunDir; task = $task; started = (Get-Date).ToString('o') } }
    $r = $runs[$k]; if ($r -isnot [System.Collections.IDictionary]) { $h = [ordered]@{}; foreach ($p in $r.PSObject.Properties) { $h[$p.Name] = $p.Value }; $r = $h }
    $r['outcome'] = $Outcome; $r['result'] = $(if ($Text.Length -gt 3000) { $Text.Substring(0, 3000) } else { $Text }); $r['ended'] = (Get-Date).ToString('o')
    $runs[$k] = $r; Save-PhoneJson 'runs.json' $runs
}
function Close-Question([string]$Qid, [string]$Note) {
    $tok = $open[$Qid]; if (-not $tok) { return }
    $qs = Read-PhoneJson 'questions.json'
    if ($qs.Contains($tok)) { Clear-PhoneButtons ([long]$qs[$tok].message); $qs.Remove($tok); Save-PhoneJson 'questions.json' $qs }
    $open.Remove($Qid)
    if ($Note) { $null = Send-Phone $Note -Quiet }
}
while ($true) {
    # @(...) around all of it: assigning an if-block's output turns a one-line file into a plain string (then [0] is '{')
    # shared read (the agent appends to it all the time); a half-written last line waits for the next round
    $raw = if (Test-Path $ev) { try { Read-SharedText $ev } catch { '' } } else { '' }
    $lines = @(if ($raw) { $raw.Substring(0, $raw.LastIndexOf("`n") + 1) -split "`r?`n" | Where-Object { $_ } })
    $ended = $false
    for (; $seen -lt $lines.Count; $seen++) {
        $e = try { $lines[$seen] | ConvertFrom-Json } catch { continue }
        switch ([string]$e.kind) {
            { $_ -in 'ask', 'approve' } {
                $tok = New-PhoneToken
                $choices = @($e.choices | Where-Object { $_ } | Select-Object -First 5)
                $btn = @(for ($i = 0; $i -lt $choices.Count; $i++) { @{ text = [string]$choices[$i]; data = "q:$tok`:$i" } })
                $why = if ($e.why) { "`n(why it asks: $($e.why))" } else { '' }
                $hint = if ($choices) { "`nPress a button, or reply with what to do instead." } else { "`nReply with your answer." }
                $msg = Send-Phone "$(if ($e.kind -eq 'approve') { 'OK to do this? ' } else { '' })$($e.text)$why$hint" $btn
                $qs = Read-PhoneJson 'questions.json'
                $qs[$tok] = [ordered]@{ dir = $RunDir; qid = [string]$e.id; choices = $choices; message = $(if ($msg) { [long]$msg.message_id } else { 0 }); asked = (Get-Date).ToString('o') }
                Save-PhoneJson 'questions.json' $qs
                $open[[string]$e.id] = $tok
                $asked[[string]$e.id] = @{ at = Get-Date; text = [string]$e.text; reminded = $false }
            }
            'answer' { Close-Question ([string]$e.id) ''; $asked.Remove([string]$e.id) }
            'act' { $lastStep = [string]$e.text }
            'end' {
                $o = [string]$e.outcome
                $head = switch ($o) { 'done' { 'Done' } 'stopped' { 'Stopped' } 'gave_up' { 'Gave up' } default { 'It ended' } }
                $body = ([string]$e.text).Trim()
                $null = Send-Phone "$head ($([int]$e.steps) steps): $task`n`n$(if ($body) { $body } else { '(no summary)' })"
                try { Save-RunResult $o $body } catch { }
                $ended = $true
            }
        }
    }
    if ($ended) { break }
    if (-not (Test-PhoneRunAlive $RunDir) -and ((Get-Date) - $t0).TotalSeconds -gt 60) {
        $null = Send-Phone "The run stopped without finishing: $task. The page (Agent runs) has its log."
        try { Save-RunResult 'crashed' 'It stopped without finishing.' } catch { }
        break
    }
    $waiting = @($asked.Values | Sort-Object { $_.at })
    if ($waiting) {                                                       # it is waiting for you, not working
        $q = $waiting[0]
        if (-not $q.reminded -and ((Get-Date) - $q.at).TotalMinutes -ge 5) {
            $null = Send-Phone "Still waiting for your answer (it gives up after 30 minutes): $(Clip $q.text 3500)"
            $q.reminded = $true
        }
        $lastNews = Get-Date
    } elseif (((Get-Date) - $lastNews).TotalMinutes -ge 5 -and $lastStep) {     # every 5 minutes: what it's on
        $null = Send-Phone "Still working on it: $(Clip $lastStep 280)" -Quiet; $lastNews = Get-Date
    }
    Start-Sleep -Milliseconds 1500
}
foreach ($q in @($open.Keys)) { Close-Question $q '' }
