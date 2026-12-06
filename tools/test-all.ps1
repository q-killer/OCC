<#
  test-all.ps1 - every automatic check in one go, with one summary at the end. Changes nothing outside temp folders.
    powershell -ExecutionPolicy Bypass -File tools\test-all.ps1            this computer, the watcher, task routing
    powershell -ExecutionPolicy Bypass -File tools\test-all.ps1 -Goose     also Goose's 7 agent jobs (slower)
    powershell -ExecutionPolicy Bypass -File tools\test-all.ps1 -Quick     skip the routing comparison
    ... -NoScreen     skip seeing and using the screen (Windows: it opens a test window and moves the mouse for ~30 s)
  Routing is tested with the model this PC picks (and lfm3:1.7b if it's installed: the small-PC fallback).
#>
param([switch]$Goose, [switch]$Quick, [switch]$NoScreen)
$ErrorActionPreference = 'Stop'
$Kit = Split-Path $PSScriptRoot -Parent
$Oa = Join-Path $Kit 'openadapt'
. (Join-Path $Oa 'llm.ps1')
$shell = Get-KitShell
$results = New-Object System.Collections.Generic.List[object]
function Invoke-Part([string]$name, [string]$file, [string[]]$args2, [string]$pass, [string]$dir = $Kit) {
    Write-Host "`n#### $name" -ForegroundColor Cyan
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Push-Location $dir
    try { $out = & $shell -NoProfile -ExecutionPolicy Bypass -File $file @args2 2>&1 | ForEach-Object { "$_" } } finally { Pop-Location }
    $out | ForEach-Object { Write-Host $_ }
    $text = $out -join "`n"
    $ok = $text -match $pass
    $results.Add([pscustomobject]@{ Part = $name; Result = $(if ($ok) { 'PASS' } else { 'CHECK' }); Minutes = [math]::Round($sw.Elapsed.TotalMinutes, 1)
                                   Note = (($out | Where-Object { $_ -match 'FAIL|problem|failed|\d+/\d+' } | Select-Object -Last 2) -join ' | ') })
}
Invoke-Part 'This computer' (Join-Path $Kit 'test-platform.ps1') @() 'All required checks passed'
if ((Get-KitPlatform).IsWindows) {                                 # the field reports: read-only, ~20 s together
    Invoke-Part 'Hardware inventory' (Join-Path $PSScriptRoot 'hw-inventory.ps1') @() 'Read-only: nothing was changed'
    Invoke-Part 'Files: download, copy to shares, documents' (Join-Path $PSScriptRoot 'test-files.ps1') @() 'All file-tool checks passed'
    Invoke-Part 'Wi-Fi survey' (Join-Path $PSScriptRoot 'wifi-survey.ps1') @() 'Read-only|no Wi-Fi adapter|location access'
    Invoke-Part 'Network survey' (Join-Path $PSScriptRoot 'network-survey.ps1') @() 'Nothing was changed on any device'
}
Invoke-Part 'Message watcher safety' (Join-Path $PSScriptRoot 'test-watch.ps1') @() 'All watcher checks passed'
if ((Get-KitPlatform).IsWindows -and -not $NoScreen) {
    $winPs = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'     # Windows OCR needs 5.1
    Write-Host "`n#### Seeing and using the screen" -ForegroundColor Cyan
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $out = & $winPs -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Oa 'hands.ps1') -SelfTest 6>&1 2>&1 | ForEach-Object { "$_" }
    $out | ForEach-Object { Write-Host $_ }
    $results.Add([pscustomobject]@{ Part = 'Seeing and using the screen'; Result = $(if (($out -join "`n") -match 'All checks passed') { 'PASS' } else { 'CHECK' })
                                   Minutes = [math]::Round($sw.Elapsed.TotalMinutes, 1); Note = (($out | Where-Object { $_ -match 'FAIL' } | Select-Object -First 2) -join ' | ') })
}
Invoke-Part 'Web page watching' (Join-Path $PSScriptRoot 'changedetection/test-page-watch.ps1') @() ', 0 failed'
$py = Get-KitPython
if ($py) {                                                      # the game demo's players, without a screen
    Write-Host "`n#### Game demo players" -ForegroundColor Cyan
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $out = & { $ErrorActionPreference = 'Continue'; & $py -I (Join-Path $Oa 'demo/test_demo.py') 2>&1 | ForEach-Object { "$_" } }
    $out | ForEach-Object { Write-Host $_ }
    $results.Add([pscustomobject]@{ Part = 'Game demo players'; Result = $(if (($out -join "`n") -match 'all checks passed') { 'PASS' } else { 'CHECK' })
                                   Minutes = [math]::Round($sw.Elapsed.TotalMinutes, 1); Note = (($out | Where-Object { $_ -match 'FAIL' } | Select-Object -First 2) -join ' | ') })
}
if (-not $Quick) {
    $url = if ($env:OLLAMA_HOST -match '^https?://') { $env:OLLAMA_HOST } else { 'http://127.0.0.1:11434' }
    $models = @(Select-Model -Role planner -Url $url)
    $installed = try { @((Invoke-RestMethod "$url/api/tags" -TimeoutSec 5).models.name) } catch { @() }
    if ($installed -contains 'lfm3:1.7b' -and $models -notcontains 'lfm3:1.7b') { $models += 'lfm3:1.7b' }
    Invoke-Part "Task routing ($($models -join ', '))" (Join-Path $Oa 'compare-models.ps1') @('-Models', ($models -join ','), '-Suite', 'all') 'Saved:' $Oa
}
if ($Goose) { Invoke-Part 'Goose agent jobs' (Join-Path $PSScriptRoot 'goose/test-goose.ps1') @() 'Saved:' }

Write-Host "`n================ SUMMARY ================" -ForegroundColor Cyan
foreach ($r in $results) {
    Write-Host ("{0,-6} {1,-45} {2,5} min  {3}" -f $r.Result, $r.Part, $r.Minutes, $r.Note) -ForegroundColor $(if ($r.Result -eq 'PASS') { 'Green' } else { 'Yellow' })
}
Write-Host "(CHECK = look at that part's output above; routing scores are shown in its table.)" -ForegroundColor DarkGray
