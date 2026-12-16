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
$task = try { ((Read-SharedText (Join-Path $RunDir 'request.txt')) -replace '\s+', ' ').Trim() } catch { 'the task' }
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
            }
            'answer' { Close-Question ([string]$e.id) '' }
            'act' { $lastStep = [string]$e.text }
            'end' {
                $o = [string]$e.outcome
                $head = switch ($o) { 'done' { 'Done' } 'stopped' { 'Stopped' } 'gave_up' { 'Gave up' } default { 'It ended' } }
                $body = ([string]$e.text).Trim()
                $null = Send-Phone "$head ($([int]$e.steps) steps): $task`n`n$(if ($body) { $body } else { '(no summary)' })"
                $ended = $true
            }
        }
    }
    if ($ended) { break }
    if (-not (Test-PhoneRunAlive $RunDir) -and ((Get-Date) - $t0).TotalSeconds -gt 60) {
        $null = Send-Phone "The run stopped without finishing: $task. The page (Agent runs) has its log."
        break
    }
    if (((Get-Date) - $lastNews).TotalMinutes -ge 5 -and $lastStep) {     # every 5 minutes: what it's on
        $null = Send-Phone "Still working on it: $($lastStep.Substring(0, [math]::Min(200, $lastStep.Length)))" -Quiet; $lastNews = Get-Date
    }
    Start-Sleep -Milliseconds 1500
}
foreach ($q in @($open.Keys)) { Close-Question $q '' }
