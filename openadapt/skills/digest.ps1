<#
  digest.ps1 - a short summary of what Open Cruise Control did and what's waiting for you. Read-only; no model needed.
    digest.ps1               the last 24 hours, printed and sent as a notice
    digest.ps1 -Hours 168    the last week
  Good as a schedule: "every weekday at 7:45, send me the summary".
#>
param([int]$Hours = 24, [ValidateSet('yes', 'no')][string]$Notify = 'yes')
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
. (Join-Path $Root 'stats.ps1')
. (Join-Path $Root 'notify.ps1')
$logs = Join-Path $Root 'logs'
$since = (Get-Date).AddHours(-$Hours)
function Read-Jsonl([string]$f) { if (Test-Path $f) { @(Get-Content $f -Encoding UTF8 | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } }) } else { @() } }
$titles = @{}; Get-ChildItem (Join-Path $Root 'journeys') -Directory | ForEach-Object { $f = Join-Path $_.FullName 'journey.json'; if (Test-Path $f) { $j = Get-Content $f -Raw | ConvertFrom-Json; $titles[$j.id] = $j.title } }
$name = { param($id) if ($titles[$id]) { $titles[$id] } else { $id } }

$runs = @(Read-Jsonl (Join-Path $logs 'journeys.jsonl') | Where-Object { (ConvertTo-KitTime $_.time) -ge $since -and (Get-OutcomeClass $_) -in 'ok', 'failed' })
$ok = @($runs | Where-Object { (Get-OutcomeClass $_) -eq 'ok' }); $failed = @($runs | Where-Object { (Get-OutcomeClass $_) -eq 'failed' })
$skipped = @(Read-Jsonl (Join-Path $logs 'journeys.jsonl') | Where-Object { (ConvertTo-KitTime $_.time) -ge $since -and [string]$_.outcome -like 'cancelled: not yet trusted*' })
$msgs = @(Read-Jsonl (Join-Path $logs 'watch.jsonl') | Where-Object { (ConvertTo-KitTime $_.time) -ge $since -and -not $_.dryRun })
# Inbox: latest status per message
$latest = @{}; foreach ($e in Read-Jsonl (Join-Path $logs 'inbox.jsonl')) { if ($latest.ContainsKey($e.id)) { foreach ($p in $e.PSObject.Properties) { $latest[$e.id] | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value -Force } } else { $latest[$e.id] = $e } }
$waiting = @($latest.Values | Where-Object { $_.status -eq 'waiting' })
$sites = if (Test-Path (Join-Path $logs 'site-check.json')) { Get-Content (Join-Path $logs 'site-check.json') -Raw | ConvertFrom-Json } else { $null }
$siteBad = if ($sites) { @($sites.results | Where-Object { -not $_.up -or $_.problem }) } else { @() }
. (Join-Path $Root 'platform.ps1')
$broken = @(Get-KitSchedules | Where-Object { $_.Broken })

$lines = New-Object System.Collections.Generic.List[string]
$span = if ($Hours -eq 24) { 'the last 24 hours' } elseif ($Hours % 24 -eq 0) { "the last $($Hours / 24) days" } else { "the last $Hours hours" }
$lines.Add("In $span`: $($ok.Count) task(s) done$(if ($failed) { ", $($failed.Count) stopped" })$(if ($msgs) { "; $($msgs.Count) message(s) looked at, $(@($msgs | Where-Object decision -eq 'run').Count) acted on" }).")
if ($ok) { $lines.Add('Done: ' + ((@($ok | Group-Object journey | ForEach-Object { "$(& $name $_.Name)$(if ($_.Count -gt 1) { " x$($_.Count)" })" })) -join ', ')) }
foreach ($f in $failed | Select-Object -First 5) { $lines.Add("Stopped: $(& $name $f.journey) - $($f.outcome)") }
if ($waiting) { $lines.Add("Waiting for your OK: $($waiting.Count) - " + ((@($waiting | Select-Object -First 3 | ForEach-Object { "$($_.title) (from $(if ($_.fromName) { $_.fromName } else { $_.from }))" })) -join '; ')) }
if ($skipped) { $lines.Add("Scheduled runs skipped (task not trusted yet): $($skipped.Count)") }
foreach ($s in $siteBad) { $lines.Add("Site: $($s.site) - $(if (-not $s.up) { 'DOWN ' })$($s.problem)") }
foreach ($b in $broken) { $lines.Add("Schedule '$($b.Name)' points at an old location - schedule it again.") }
if ($lines.Count -eq 1 -and -not $ok -and -not $msgs) { $lines[0] = "Nothing happened in $span, and nothing is waiting for you." }

$text = $lines -join "`n"
Write-Host $text
if ($Notify -eq 'yes') { $null = Send-Notice -Title 'Open Cruise Control: summary' -Body $text }
