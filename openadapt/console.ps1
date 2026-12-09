<#
  console.ps1 - Open Cruise Control in a terminal: no browser needed. Type a request; the agent works it out here,
  and asks here before anything it can't undo (type y / n, or what to do instead).
    tools\occ-terminal.bat            (or the tray icon's "Open in a terminal")
    console.ps1 -Task "how much space is left on C:"     one request, then it stays open for the next
  Each request is a normal run (logs\agent\<time>-console-...), so the page lists it too. Ready-made tasks: type
  "tasks" (ask.ps1). Enter on an empty line quits.
#>
param([string]$Task = '')
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent-run.ps1')
. (Join-Path $PSScriptRoot 'status.ps1')
$Host.UI.RawUI.WindowTitle = 'Open Cruise Control - terminal'
$ver = try { (Get-Content (Join-Path (Split-Path $PSScriptRoot -Parent) 'VERSION') -TotalCount 1).Trim() } catch { '' }
Write-Host "`n  Open Cruise Control $ver - terminal" -ForegroundColor Cyan
Write-Host '  Type what you want done, in your own words. It asks here before anything it can''t undo.' -ForegroundColor DarkGray
Write-Host '  "tasks" = the ready-made tasks.  Empty line = quit.' -ForegroundColor DarkGray
if (-not (Start-KitModelEngine)) { Write-Host '  The model engine (Ollama) is not running and the kit''s copy was not found: run install-occ.bat.' -ForegroundColor Red; Read-Host '  Enter to close' | Out-Null; exit 1 }
$why = Get-RestartPending
if ($why) { Write-Host "  Note: Windows is waiting to restart ($why). A restart stops whatever is running." -ForegroundColor Yellow }
while ($true) {
    $req = if ($Task) { $Task } else { Read-Host "`n  OCC" }
    $Task = ''
    $req = "$req".Trim()
    if (-not $req) { break }
    if ($req -eq 'tasks') { & (Join-Path $PSScriptRoot 'ask.ps1'); continue }
    $dir = New-AgentRun $req 'console'
    $null = Invoke-AgentConsole $dir
    $r = Get-AgentResult $dir
    if ($r) { Write-Host "`n  [$($r.outcome)] $($r.answer)" -ForegroundColor $(if ($r.outcome -eq 'done') { 'Green' } else { 'Yellow' }) }
    Write-Host "  (log: $dir)" -ForegroundColor DarkGray
}
