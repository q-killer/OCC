<#
  activity-report.ps1 - a record of everything Open Cruise Control did, for your manager, IT or an audit. Read-only.
    activity-report.ps1                    last 30 days, values hidden (only their length is shown)
    activity-report.ps1 -Days 90 -Redact no
  Each row: when, computer, user, task, how it was started (typed, page, message watcher, schedule), outcome,
  and the values used. Saves CSV (for Excel) and HTML (to read or print) in logs/reports.
#>
param([int]$Days = 30, [ValidateSet('yes', 'no')][string]$Redact = 'yes', [switch]$NoOpen)
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
. (Join-Path $Root 'stats.ps1')
. (Join-Path $Root 'platform.ps1')
$since = (Get-Date).AddDays(-$Days)
$log = Join-Path $Root 'logs/journeys.jsonl'
if (-not (Test-Path $log)) { throw 'Nothing has been logged yet.' }
$titles = @{}; Get-ChildItem (Join-Path $Root 'journeys') -Directory | ForEach-Object { $f = Join-Path $_.FullName 'journey.json'; if (Test-Path $f) { $j = Get-Content $f -Raw | ConvertFrom-Json; $titles[$j.id] = $j.title } }

function Get-Route($e) {
    $p = [string]$e.planner
    if ($p -match 'watcher') { 'message watcher' } elseif ($p -match 'via page') { 'page' } elseif ($p -eq 'fixed' -or [string]$e.prompt -like 'scheduled:*') { 'schedule' }
    elseif ($p -like 'keyword*') { 'typed (keyword match)' } elseif ($p) { 'typed' } else { '' }
}
$rows = @(Get-LogEntries $log | Where-Object { $_.journey -and (ConvertTo-KitTime $_.time) -ge $since } | Sort-Object { ConvertTo-KitTime $_.time } | ForEach-Object {
    $vals = if ($_.params) { @($_.params.PSObject.Properties | ForEach-Object { if ($Redact -eq 'yes') { "$($_.Name)=[$(([string]$_.Value).Length) chars]" } else { "$($_.Name)=$($_.Value)" } }) -join '; ' } else { '' }
    $changed = if ($_.edits) { @($_.edits.PSObject.Properties.Name) -join ', ' } else { '' }
    [pscustomobject][ordered]@{
        Time = (ConvertTo-KitTime $_.time).ToString('yyyy-MM-dd HH:mm'); Computer = [string]$_.computer; User = [string]$_.user
        Task = $(if ($titles[$_.journey]) { $titles[$_.journey] } else { $_.journey }); StartedBy = (Get-Route $_)
        Outcome = [string]$_.outcome; Reason = [string]$_.reason; ValuesChangedByPerson = $changed; Values = $vals; Model = [string]$_.model
    }
})
if (-not $rows) { Write-Host "Nothing logged in the last $Days days."; return }
$dir = Join-Path $Root 'logs/reports'; New-Item -ItemType Directory -Force $dir | Out-Null
$base = Join-Path $dir ("activity-{0:yyyy-MM-dd}-{1}d" -f (Get-Date), $Days)
$rows | Export-Csv "$base.csv" -NoTypeInformation -Encoding UTF8

$enc = { param($s) [Net.WebUtility]::HtmlEncode([string]$s) }
$byOutcome = $rows | Group-Object { if ($_.Outcome -match '^(ok|success|succeeded|completed?)$') { 'done' } elseif ($_.Outcome -like 'failed*' -or $_.Outcome -like 'error*') { 'stopped' } elseif ($_.Outcome -like 'declined*') { 'declined' } elseif ($_.Outcome -like 'cancelled*') { 'skipped' } else { 'other' } }
$pol = Get-KitPolicy
$html = @"
<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>Open Cruise Control activity</title>
<style>body{font:14px/1.45 "Segoe UI",system-ui,sans-serif;margin:2rem;color:#1b1b1f}table{border-collapse:collapse;width:100%}
th,td{border-bottom:1px solid #e3e3e8;padding:.35rem .5rem;text-align:left;vertical-align:top}th{background:#f4f4f7}
.meta{color:#555}.k{display:inline-block;margin-right:1.2rem}</style></head><body>
<h1>Open Cruise Control activity</h1>
<p class="meta">Last $Days days, generated $(Get-Date -Format 'yyyy-MM-dd HH:mm') on $(& $enc ([Environment]::MachineName)) by $(& $enc ([Environment]::UserName)).
Values $(if ($Redact -eq 'yes') { 'hidden (length only)' } else { 'shown' }). $(if ($pol.managed) { 'Organization policy in effect: ' + (& $enc (($pol.sources) -join ', ')) + '.' })</p>
<p>$(($byOutcome | ForEach-Object { "<span class=""k""><b>$($_.Count)</b> $($_.Name)</span>" }) -join '')</p>
<table><tr><th>Time</th><th>Computer</th><th>User</th><th>Task</th><th>Started by</th><th>Outcome</th><th>Changed by person</th><th>Values</th></tr>
$(($rows | ForEach-Object { "<tr><td>$($_.Time)</td><td>$(& $enc $_.Computer)</td><td>$(& $enc $_.User)</td><td>$(& $enc $_.Task)</td><td>$(& $enc $_.StartedBy)</td><td>$(& $enc ((@($_.Outcome, $_.Reason) | Where-Object { $_ }) -join ': '))</td><td>$(& $enc $_.ValuesChangedByPerson)</td><td>$(& $enc $_.Values)</td></tr>" }) -join "`n")
</table></body></html>
"@
[IO.File]::WriteAllText("$base.html", $html, (New-Object Text.UTF8Encoding($false)))
Write-Host "$($rows.Count) entries: $(($byOutcome | ForEach-Object { "$($_.Count) $($_.Name)" }) -join ', ')."
Write-Host "Saved: $base.csv and $base.html" -ForegroundColor Green
if (-not $NoOpen -and -not $env:FK_SCHEDULED) { Open-KitUrl "$base.html" }
