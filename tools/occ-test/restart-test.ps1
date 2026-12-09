<#
  restart-test.ps1 - checks openadapt\status.ps1's restart handling on made-up runs in a temp folder. Changes nothing else.
    powershell -ExecutionPolicy Bypass -File tools\occ-test\restart-test.ps1        (also run by umbrella-test.ps1)
  Four runs around a pretend restart: one that was working until just before it (must become INTERRUPTED, with a closing
  line in its log), one still working after it, one that had finished, and one that died days earlier (all three left
  alone). Exit code = failures.
#>
$ErrorActionPreference = 'Stop'
$Kit = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
. (Join-Path $Kit 'openadapt\status.ps1')
$tmp = Join-Path $env:TEMP "occ-restart-test-$PID"; New-Item -ItemType Directory -Force $tmp | Out-Null
$boot = (Get-Date).AddHours(-1)
function New-Run([string]$name, [datetime]$beat, [switch]$Finished) {
    $d = Join-Path $tmp $name; New-Item -ItemType Directory $d | Out-Null
    Set-Content (Join-Path $d 'request.txt') "task $name"
    Set-Content (Join-Path $d 'events.jsonl') '{"n":1,"t":"x","kind":"start","text":"go"}'
    $hb = Join-Path $d 'heartbeat'; Set-Content $hb ''; (Get-Item $hb).LastWriteTime = $beat
    if ($Finished) { Set-Content (Join-Path $d 'state.json') '{"outcome":"done","answer":"ok"}' }
    $d
}
$cut = New-Run '20261209-020000-cut' $boot.AddMinutes(-10)
$live = New-Run '20261209-040000-live' (Get-Date)
$done = New-Run '20261209-010000-done' $boot.AddMinutes(-30) -Finished
$old = New-Run '20261206-010000-old' $boot.AddDays(-3)
$fails = 0
function Check([string]$what, [bool]$ok) { if (-not $ok) { $script:fails++ }; Write-Host ("  {0}  {1}" -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $what) }
$marked = @(Set-InterruptedRuns -Boot $boot -AgentDir $tmp)
Check 'exactly one run marked' ($marked.Count -eq 1 -and $marked[0].Id -like '*-cut')
$st = Get-Content (Join-Path $cut 'state.json') -Raw | ConvertFrom-Json
Check 'it is "interrupted" with the restart in its answer' ($st.outcome -eq 'interrupted' -and $st.answer -match 'Windows restarted')
$ev = @(Get-Content (Join-Path $cut 'events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json })
Check 'its log ends with interrupted + end' ($ev[-2].kind -eq 'interrupted' -and $ev[-1].kind -eq 'end' -and $ev[-1].outcome -eq 'interrupted' -and $ev[-1].n -eq 3)
Check 'a run still working is left alone' (-not (Test-Path (Join-Path $live 'state.json')))
Check 'a finished run is left alone' ((Get-Content (Join-Path $done 'state.json') -Raw) -match '"done"')
Check 'a run that died days before is left alone' (-not (Test-Path (Join-Path $old 'state.json')))
Check 'running it again marks nothing new' (@(Set-InterruptedRuns -Boot $boot -AgentDir $tmp).Count -eq 0)
Check 'Get-RestartPending answers' ($null -eq (Get-RestartPending) -or (Get-RestartPending) -is [string])
Check 'Get-OccStatus answers' ($null -ne (Get-OccStatus).Version)
Remove-Item $tmp -Recurse -Force
Write-Host $(if ($fails) { "$fails FAILED" } else { 'ALL PASSED' })
exit $fails
