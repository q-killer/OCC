<#
  task-stats.ps1 - how well each task is working, from your own history (logs\journeys.jsonl).
  Shows each task's record, the values you correct most (where a description or model needs work), and whether
  each model's confidence number actually means anything. Saves logs\task-stats.json (used for earned autonomy later).
#>
param([string]$LogFile = (Join-Path $PSScriptRoot '..\logs\journeys.jsonl'))
$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
. (Join-Path $Root 'stats.ps1')
$journeys = @(Get-ChildItem (Join-Path $Root 'journeys') -Directory | ForEach-Object {
    $f = Join-Path $_.FullName 'journey.json'; if (Test-Path $f) { Get-Content $f -Raw | ConvertFrom-Json } })
$st = Get-TaskStats -LogFile $LogFile -Journeys $journeys
$title = @{}; foreach ($j in $journeys) { $title[$j.id] = $j.title }

Write-Host "`nTASK RECORD  ($($st.Entries) logged requests)" -ForegroundColor Cyan
$st.Tasks | Where-Object Proposed | Sort-Object Proposed -Descending | ForEach-Object {
    [pscustomobject]@{ Task = $(if ($title[$_.JourneyId]) { $title[$_.JourneyId] } else { $_.JourneyId }); Proposed = $_.Proposed; Ran = $_.Ran
                       'OK %' = $(if ($null -ne $_.SuccessRate) { [int](100 * $_.SuccessRate) } else { '' })
                       'Right first try %' = [int](100 * $_.FirstTryRate); Changed = $_.Edited; 'Wrong task' = $_.WrongTask; Streak = $_.CleanStreak }
} | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
$unused = @($st.Tasks | Where-Object { -not $_.Proposed } | ForEach-Object { $title[$_.JourneyId] } | Where-Object { $_ })
if ($unused) { Write-Host "Never used yet: $($unused -join ', ')" -ForegroundColor DarkGray }

if ($st.HotValues) {
    Write-Host "`nVALUES YOU CORRECT MOST" -ForegroundColor Cyan
    $st.HotValues | Select-Object -First 10 | Format-Table Task, Value, Times, Example -AutoSize | Out-String -Width 200 | Write-Host
    $top = $st.HotValues[0]
    if ($top.Times -ge 3) { Write-Host "Suggestion: clarify the description of '$($top.Value)' in the $($top.Task) task card (journeys\...\journey.json), or add an example like $($top.Example)." -ForegroundColor Yellow }
}
if ($st.Models) {
    Write-Host "`nIS THE MODEL'S CONFIDENCE WORTH ANYTHING?" -ForegroundColor Cyan
    $st.Models | Format-Table Model, Plans, RightAsIs, Wrong, ConfWhenRight, ConfWhenWrong, Verdict -AutoSize | Out-String -Width 220 | Write-Host
}
$real = @(Get-HarvestedTests -LogFile $LogFile -Journeys $journeys)
Write-Host "Test cases harvested from your use: $($real.Count)  (run: .\compare-models.ps1 -Suite real)"
$out = Join-Path (Split-Path $LogFile -Parent) 'task-stats.json'
[ordered]@{ time = (Get-Date).ToString('o'); tasks = $st.Tasks; hotValues = $st.HotValues; models = $st.Models; harvestedTests = $real.Count } |
    ConvertTo-Json -Depth 5 | Set-Content -Encoding UTF8 $out
Write-Host "Saved: $out"
