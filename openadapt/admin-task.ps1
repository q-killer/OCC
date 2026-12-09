<#
  admin-task.ps1 - admin mode: run ONE agent task as administrator, after Windows' own admin prompt.
    admin-task.ps1 -Task "update TurboTax: Online > Check for Updates, install them, then start it"
    tools\admin-task.bat                     (asks what to do)
    the front door's "As administrator" button (next to Go): this first half then runs hidden, only the admin window shows
  Why: Windows won't let a normal program click or type in a program that runs as administrator (an installer,
  TurboTax started by its installer, an updater, Task Manager). OCC normally runs without admin, so those windows are
  out of its reach. Admin mode lifts that for one task:
    1. You type the task here (no admin yet).
    2. Windows asks "Do you want to allow this app to make changes?" - only you can answer that.
    3. A separate administrator window shows the task again and asks you to confirm it there.
    4. The agent does the task in that window. Steps that can't be undone (sending, buying or paying, typing a saved
       password, deleting, installing) still stop and ask you, in that window, whatever settings.json says.
    5. When the task ends, the administrator window closes and nothing keeps admin rights.
  Approvals are typed into the administrator window itself: ordinary programs can't type into it (Windows blocks
  that), so nothing else on the PC can answer for you. Never runs unattended, on a schedule, or from away mode.
  IT can switch it off: policy.json "admin": false. The run's log is in logs\agent\<time>-admin-...\ like any run.
#>
param(
    [string]$Task = '',
    [string]$TaskFile = '',          # the task in a text file (the front door's "As administrator" button); removed once read
    [string]$RunDir = '',            # internal: the elevated half gets the run folder the first half prepared
    [switch]$Elevated                # internal: set by the first half when it starts the second
)
$ErrorActionPreference = 'Stop'
$Here = $PSScriptRoot
. (Join-Path $Here 'platform.ps1')         # Get-KitPython, Get-KitPolicy
. (Join-Path $Here 'agent-run.ps1')        # New-AgentRun, Invoke-AgentConsole (shared with console.ps1)

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Stop-With([string]$msg) {
    Write-Host $msg -ForegroundColor Red
    if ($Elevated) { Read-Host 'Press Enter to close' | Out-Null }                   # its own window: let it be read
    if ($TaskFile) { Set-Content -LiteralPath (Join-Path $Here 'logs/admin-mode-last.txt') -Value "$(Get-Date -Format s)  $msg" -Encoding UTF8 }
    exit 1
}

if (-not (Get-KitPlatform).IsWindows) { Stop-With 'Admin mode is for Windows (it lifts the Windows rule that keeps normal programs out of admin windows).' }
if (-not (Get-KitPolicy).admin) { Stop-With 'Your organization has switched off admin mode (policy.json "admin": false).' }
if ($env:FK_SCHEDULED -eq '1') { Stop-With 'Admin mode needs someone at the PC; it is never run on a schedule or from away mode.' }
$py = Get-KitPython
if (-not $py) { Stop-With 'The kit''s Python isn''t installed: run openadapt\setup-openadapt.ps1 first.' }

# ---- first half: no admin. Prepare the run, then ask Windows to start the second half as administrator ----------
if (-not $Elevated) {
    if ($TaskFile -and (Test-Path -LiteralPath $TaskFile)) {
        $Task = Get-Content -LiteralPath $TaskFile -Raw -Encoding UTF8; Remove-Item -LiteralPath $TaskFile -Force
    }
    $Task = $Task.Trim()
    if (-not $Task) { $Task = (Read-Host 'What should OCC do as administrator').Trim() }
    if (-not $Task) { Stop-With 'Nothing to do.' }
    $dir = New-AgentRun $Task 'admin'
    Write-Host 'Windows will ask whether to allow this. Choose Yes to run the task as administrator, or No to cancel.' -ForegroundColor Yellow
    $ps = (Get-Process -Id $PID).Path
    $args2 = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Elevated -RunDir `"$dir`""
    try { $p = Start-Process -FilePath $ps -ArgumentList $args2 -Verb RunAs -PassThru }
    catch { Stop-With 'Cancelled: Windows'' admin prompt was not accepted. Nothing was run.' }
    Write-Host "Running in the administrator window. Log: $dir" -ForegroundColor DarkGray
    $p.WaitForExit()
    $s = Get-AgentResult $dir
    if ($s) { Write-Host "Result: $($s.outcome) $($s.answer)" }
    exit $p.ExitCode
}

# ---- second half: administrator. Confirm here (nothing else can type in this window), then run the agent --------
$Host.UI.RawUI.WindowTitle = 'Open Cruise Control - ADMIN MODE (one task)'
if (-not (Test-Admin)) { Stop-With 'This window is not running as administrator, so admin mode would not help. Nothing was run.' }
$logs = [IO.Path]::GetFullPath((Join-Path $Here 'logs/agent'))
$RunDir = [IO.Path]::GetFullPath($RunDir)
if (-not $RunDir.StartsWith($logs + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or
    (Split-Path $RunDir -Leaf) -notmatch '^\d{8}-\d{6}-admin-[a-z0-9-]*$' -or -not (Test-Path (Join-Path $RunDir 'request.txt'))) {
    Stop-With 'That is not an admin-mode run folder. Nothing was run.'
}
$task = (Get-Content (Join-Path $RunDir 'request.txt') -Raw -Encoding UTF8).Trim()
Write-Host ''
Write-Host '  ADMIN MODE: OCC will do this one task with administrator rights:' -ForegroundColor Yellow
Write-Host ''
Write-Host "    $task" -ForegroundColor White
Write-Host ''
Write-Host '  Steps that can''t be undone still stop and ask you here. Ctrl+C stops it at any time.' -ForegroundColor DarkGray
if ((Read-Host '  Run it? (y/n)').Trim() -notmatch '^(y|yes)$') { Write-Host 'Cancelled. Nothing was run.'; Start-Sleep 2; exit 2 }

$code = Invoke-AgentConsole $RunDir -Admin              # approvals: settings.json, but never "never" here
Write-Host ''
# Close by itself, so finished admin windows don't pile up; a key keeps it open to read.
Write-Host "  Done (exit $code). This window closes in 15 seconds; press a key to keep it open." -ForegroundColor DarkGray
$until = (Get-Date).AddSeconds(15); $keep = $false
while ((Get-Date) -lt $until) { if ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true); $keep = $true; break }; Start-Sleep -Milliseconds 200 }
if ($keep) { Read-Host '  Press Enter to close' | Out-Null }
exit $code
