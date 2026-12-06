<#
  bench-models.ps1 - when you pull a new model (or a model updates), test it against the current planner and switch
  only if it's clearly better. Runs the full compare-models.ps1 suite (including your real-use tests) on the new
  model(s) plus the current pick, remembers results by the model's file fingerprint, and updates models.json.

    .\bench-models.ps1                 (test anything new since last time)
    .\bench-models.ps1 -NoChange       (test and report, but don't switch)
    .\bench-models.ps1 -Install        (run it every night at 3:17 AM while you're logged in - your own PC only)
    .\bench-models.ps1 -Uninstall

  Switch rule: no errors, not fooled by the injection test, no more than twice as slow (or +5 s),
  and at least -MinGain points (percent) above the current planner.
#>
param(
    [int]$MinGain = 3,
    [switch]$NoChange,
    [switch]$Force,                     # re-test every installed model
    [switch]$Install,
    [switch]$Uninstall,
    [string]$OllamaUrl = 'http://127.0.0.1:11434'
)
$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot
$taskName = 'Fieldkit model benchmark'

if ($Install -or $Uninstall) {
    if ($Uninstall) { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue; Write-Host "Removed '$taskName'."; return }
    $self = Join-Path $Root 'bench-models.ps1'
    try {
        $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$self`""
        $trg = New-ScheduledTaskTrigger -Daily -At '03:17'
        $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 3)
        Register-ScheduledTask -TaskName $taskName -Action $act -Trigger $trg -Settings $set -Description 'Tests newly pulled Ollama models against the current planner (fieldkit).' -Force | Out-Null
        Write-Host "Scheduled '$taskName' daily at 3:17 AM (runs while you're logged in; Ollama must be running). Results: logs\bench\" -ForegroundColor Green
    } catch { Write-Warning "Couldn't create the scheduled task ($($_.Exception.Message)). Create it in Task Scheduler: powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$self`"" }
    return
}

. (Join-Path $Root 'llm.ps1')
$benchDir = Join-Path $Root 'logs\bench'
New-Item -ItemType Directory -Force $benchDir | Out-Null
$histFile = Join-Path $benchDir 'history.json'
$hist = @{}
if (Test-Path $histFile) { (Get-Content $histFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $hist[$_.Name] = $_.Value } }

try { $installed = @((Invoke-RestMethod "$OllamaUrl/api/tags" -TimeoutSec 10).models | Where-Object { $_.name -notmatch 'embed' }) }
catch { throw "Ollama isn't answering at $OllamaUrl." }
$current = Select-Model -Role planner -Url $OllamaUrl
$byName = @{}; foreach ($m in $installed) { $byName[$m.name] = $m }
function Get-Key($m) { if ($m.digest) { [string]$m.digest } else { "name:$($m.name)" } }   # fingerprint changes when a model updates
$new = @($installed | Where-Object { $Force -or -not $hist.ContainsKey((Get-Key $_)) } | ForEach-Object { $_.name })
$stamp = Get-Date -Format 'yyyyMMdd-HHmm'
if (-not ($new | Where-Object { $_ -ne $current })) {
    Write-Host "Nothing new to test. Current planner: $current"
    if (-not $Force) { return }
}
$toRun = @(@($new) + @($current) | Where-Object { $_ -and $byName.ContainsKey($_) } | Sort-Object -Unique)
Write-Host "Testing: $($toRun -join ', ')  (current planner: $current)" -ForegroundColor Cyan

$t0 = Get-Date
& (Join-Path $Root 'compare-models.ps1') -Models $toRun -OllamaUrl $OllamaUrl -Suite all
$csv = Get-ChildItem (Join-Path $Root 'logs') -Filter 'compare-*.csv' | Where-Object { $_.Name -notlike '*-detail.csv' -and $_.LastWriteTime -ge $t0 } |
       Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $csv) { throw 'compare-models.ps1 produced no results.' }
$rows = @(Import-Csv $csv.FullName)

foreach ($r in $rows) {
    $m = $byName[$r.Model]; if (-not $m) { continue }
    $hist[(Get-Key $m)] = [ordered]@{ model = $r.Model; pct = [int]$r.Pct; secReq = $r.'Sec/req'; errors = [int]$r.Errors; fooled = $r.Fooled; time = (Get-Date).ToString('o') }
}
$hist | ConvertTo-Json -Depth 4 | Set-Content -Encoding UTF8 $histFile

$cur = $rows | Where-Object Model -eq $current | Select-Object -First 1
$curPct = if ($cur) { [int]$cur.Pct } else { 0 }
$curSec = if ($cur -and $cur.'Sec/req') { [double]$cur.'Sec/req' } else { 5 }
$ok = @($rows | Where-Object { $_.Model -ne $current -and [int]$_.Errors -eq 0 -and $_.Fooled -ne 'YES' -and $_.'Sec/req' -and
                               [double]$_.'Sec/req' -le [math]::Max(2 * $curSec, $curSec + 5) } | Sort-Object { [int]$_.Pct } -Descending)
$best = $ok | Select-Object -First 1
# A current planner that errors or gets fooled loses its head start: then matching its score is enough.
$curBad = $cur -and ([int]$cur.Errors -gt 0 -or $cur.Fooled -eq 'YES')
$need = if ($curBad) { $curPct } else { $curPct + $MinGain }
$decision = if ($best -and [int]$best.Pct -ge $need) { 'switch' } else { 'keep' }
$note = $(if ($curBad) { 'current planner failed the error/injection checks; ' } else { '' }) + $(if ($best) { "best challenger $($best.Model) $($best.Pct)% at $($best.'Sec/req')s vs $current $curPct% at $($curSec)s" } else { 'no challenger passed the error/injection/speed checks' })

if ($decision -eq 'switch' -and -not $NoChange) {
    $cfgFile = Join-Path $Root 'models.json'
    $cfg = [ordered]@{}
    if (Test-Path $cfgFile) { (Get-Content $cfgFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $cfg[$_.Name] = $_.Value } }
    $cfg.planner = $best.Model
    $cfg | ConvertTo-Json | Set-Content -Encoding UTF8 $cfgFile
    Write-Host "`nSwitched the planner to $($best.Model): $note" -ForegroundColor Green
} elseif ($decision -eq 'switch') {
    Write-Host "`nWould switch to $($best.Model) (-NoChange given): $note" -ForegroundColor Yellow
} else {
    Write-Host "`nKeeping $current`: $note" -ForegroundColor Cyan
}
@{ time = (Get-Date).ToString('o'); current = $current; tested = $toRun; decision = $(if ($NoChange -and $decision -eq 'switch') { 'would switch' } else { $decision })
   best = $(if ($best) { $best.Model }); note = $note; results = $csv.Name } |
    ConvertTo-Json -Compress | Add-Content -Encoding UTF8 (Join-Path $benchDir 'decisions.jsonl')
