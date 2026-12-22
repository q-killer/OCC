<#
  figure-it-out.ps1 - the agent in this console window (agent\occ_agent.py; the page runs the same agent).
    figure-it-out.ps1 run WizTree and tell me what is using the most space on C:
    figure-it-out.ps1 -Task "..." -Learned <journeys\learned-* folder>        (a task it worked out and saved before)
    figure-it-out.ps1 -Macro <journeys\macro-* folder> -ParamsJson '{"who":"a@b.c"}'   (a recorded task: replayed exactly;
                                                    the agent steps in only if a step fails, and only if someone is there)
  It shows every step, asks before anything that can't be undone, and asks you when it doesn't know. Esc or the mouse
  in the top-left corner stops it. The whole run is logged in openadapt\logs\agent\.
  settings.json "agent": model, approve (cant_undo | changes | never), max_steps, context.
#>
[CmdletBinding(PositionalBinding = $false)]       # loose words are the request, never a setting
param([string]$Task, [string]$Learned, [string]$Macro, [string]$Playbook, [string]$ParamsJson, [switch]$Approved, [int]$MaxSteps = 0, [string]$Model,
      [Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest)
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
. (Join-Path $Root 'platform.ps1'); . (Join-Path $Root 'trust.ps1')
if ($Rest) { $Task = (@($Task) + $Rest | Where-Object { $_ }) -join ' ' }
$agentOk = Test-PolicyTask 'figure-it-out'
if ($Macro) {
    if (-not (Test-Path (Join-Path $Macro 'macro.json'))) { throw "Not a recorded task folder: $Macro" }
    if (-not $Task) { $Task = [string](Get-Content (Join-Path $Macro 'journey.json') -Raw -Encoding UTF8 | ConvertFrom-Json).title }
} else {
    if (-not $Task) { $Task = Read-Host 'What do you want done?' }
    if (-not $Task) { exit 0 }
    if (-not $agentOk) { Write-Host 'Your organization has switched off the agent (policy.json).' -ForegroundColor Yellow; exit 1 }
}
$py = Get-KitPython
if (-not $py) { throw 'No kit Python. Run openadapt\setup-openadapt.ps1 (or the installer) first.' }
$set = try { (Get-Content (Join-Path $Root 'settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json).agent } catch { $null }
if (-not $Model -and $set -and $set.model) { $Model = [string]$set.model }
if (-not $MaxSteps) { $MaxSteps = if ($set -and $set.max_steps) { [int]$set.max_steps } else { 30 } }
$approve = if ($set -and $set.approve -in 'cant_undo', 'changes', 'never') { [string]$set.approve } else { 'cant_undo' }
$ctx = if ($set -and $set.context) { [int]$set.context } elseif ((Get-VramGB) -ge 8) { 16384 } else { 8192 }   # less to set aside on a CPU
$url = if ($env:FK_OLLAMA) { $env:FK_OLLAMA } else { 'http://127.0.0.1:11434' }
$tasks = Join-Path ([IO.Path]::GetTempPath()) "occ-tasks-$PID.json"
$null = Export-AgentTasks $Root $tasks
$a = @((Join-Path $Root 'agent/occ_agent.py'), '--ui', 'console', '--task', $Task, '--tasks', $tasks, '--ollama', $url,
       '--max-steps', $MaxSteps, '--approve', $approve, '--ctx', $ctx)
if ($Model) { $a += '--model', $Model }
if ($Macro) {
    $pf = Join-Path ([IO.Path]::GetTempPath()) "occ-params-$PID.json"
    [IO.File]::WriteAllText($pf, $(if ($ParamsJson) { $ParamsJson } else { '{}' }), (New-Object Text.UTF8Encoding($false)))
    $a += '--macro', $Macro, '--params', "@$pf"
    if ($Approved) { $a += '--approved' }
    if (-not $agentOk -or [Console]::IsInputRedirected) { $a += '--unattended' }     # nobody to answer, or no agent allowed: replay only
}
if ($Learned) {
    if (-not (Test-Path (Join-Path $Learned 'journey.json'))) { throw "Not a saved task folder: $Learned" }
    $a += '--learned', $Learned
}
if ($Playbook) {                                  # a fixed playbook (Tune-up): its steps run with no model unless one fails
    if (-not (Test-Path (Join-Path $Playbook 'playbook.json'))) { throw "No playbook.json in $Playbook" }
    $a += '--playbook', $Playbook
}
try { & $py -X utf8 @a } finally { Remove-Item $tasks -ErrorAction SilentlyContinue; if ($Macro) { Remove-Item $pf -ErrorAction SilentlyContinue } }
exit $LASTEXITCODE
