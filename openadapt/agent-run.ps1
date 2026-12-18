<#
  agent-run.ps1 - start one agent run in this console: shared by console.ps1 (OCC in a terminal) and admin-task.ps1.
    . openadapt\agent-run.ps1
    $dir = New-AgentRun 'list the 5 largest files in Downloads' 'console'    a run folder: request.txt + tasks.json
    $code = Invoke-AgentConsole $dir                                         the agent, approvals typed in this window
  The run folder is logs\agent\<yyyyMMdd-HHmmss>-<kind>-<words>, like the page's runs, so the page lists it too.
  Approvals: settings.json agent.approve, but never "never" here (a console means a person is at it, so it asks).
#>
if (-not (Get-Command Get-KitPython -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'platform.ps1') }
if (-not (Get-Command Export-AgentTasks -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'trust.ps1') }

function New-AgentRun([string]$Task, [string]$Kind = 'console') {
    $slug = ($Task.ToLower() -replace '[^a-z0-9]+', '-').Trim('-'); if ($slug.Length -gt 34) { $slug = $slug.Substring(0, 34).Trim('-') }
    $dir = Join-Path $PSScriptRoot ('logs/agent/' + (Get-Date -Format 'yyyyMMdd-HHmmss') + "-$Kind-$slug")
    New-Item -ItemType Directory -Force $dir | Out-Null
    [IO.File]::WriteAllText((Join-Path $dir 'request.txt'), $Task, (New-Object Text.UTF8Encoding($false)))
    $null = Export-AgentTasks $PSScriptRoot (Join-Path $dir 'tasks.json')
    $dir
}

function Invoke-AgentConsole([string]$RunDir, [switch]$Admin, [switch]$Voice) {
    $py = Get-KitPython
    if (-not $py) { throw 'The kit''s Python isn''t installed: run openadapt\setup-openadapt.ps1 first.' }
    $settings = try { (Get-Content (Join-Path $PSScriptRoot 'settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json).agent } catch { $null }
    $approve = if ($settings -and $settings.approve -in 'cant_undo', 'changes') { [string]$settings.approve } else { 'cant_undo' }
    $a = @('-X', 'utf8', (Join-Path $PSScriptRoot 'agent/occ_agent.py'), '--ui', 'console', '--run-dir', $RunDir,
           '--task-file', (Join-Path $RunDir 'request.txt'), '--tasks', (Join-Path $RunDir 'tasks.json'), '--approve', $approve)
    if ($settings.model) { $a += '--model', [string]$settings.model }
    if ($settings.max_steps) { $a += '--max-steps', [string][int]$settings.max_steps }
    if ($settings.context) { $a += '--ctx', [string][int]$settings.context }
    if ($Voice -or $settings.voice) { $a += '--voice' }   # read questions and answers aloud, listen for answers (voice.ps1)
    $env:OCC_ADMIN = $(if ($Admin) { '1' } else { '' }); $env:OCC_AGENT_INTERACTIVE = '1'; $env:FK_SCHEDULED = ''
    $env:FK_VRAM_GB = [string](Get-VramGB)   # 0 = no graphics card: the agent picks a small model and gives it more time
    # Its own process in this console (not "& $py" inside a function, which would swallow its output as the function's
    # result): it prints here and reads the approvals typed here.
    $q = { param($x) if ($x -notmatch '[\s"]') { $x } else { '"' + ($x -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"' } }
    $p = Start-Process -FilePath $py -ArgumentList (($a | ForEach-Object { & $q $_ }) -join ' ') -NoNewWindow -PassThru
    $null = $p.Handle                  # keeps the exit code readable
    $p.WaitForExit()                   # this process only: -Wait would also wait for apps the agent opened (Notepad...)
    $p.ExitCode
}

function Get-AgentResult([string]$RunDir) {
    $st = Join-Path $RunDir 'state.json'
    if (-not (Test-Path $st)) { return $null }
    try { Get-Content $st -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null }
}

# The model engine for runs started outside the page (the page starts it itself): the one already running, else the
# kit's own Ollama on 127.0.0.1 only, hidden. -> $true when it answers.
function Start-KitModelEngine {
    $url = if ($env:OLLAMA_HOST -match '^https?://') { $env:OLLAMA_HOST } else { 'http://127.0.0.1:11434' }
    $up = { try { $null = Invoke-RestMethod "$url/api/tags" -TimeoutSec 3; $true } catch { $false } }
    if (& $up) { return $true }
    $exe = Find-KitExe 'ollama'; if (-not $exe) { return $false }
    $env:OLLAMA_HOST = '127.0.0.1:11434'
    $kitModels = Join-Path (Split-Path $PSScriptRoot -Parent) 'models/ollama'
    if (-not $env:OLLAMA_MODELS -and (Test-Path $kitModels)) { $env:OLLAMA_MODELS = $kitModels }
    if (-not $env:OLLAMA_CONTEXT_LENGTH) { $env:OLLAMA_CONTEXT_LENGTH = '32768' }
    Start-Process $exe -ArgumentList 'serve' -WindowStyle Hidden | Out-Null
    for ($i = 0; $i -lt 40; $i++) { Start-Sleep -Milliseconds 250; if (& $up) { return $true } }
    $false
}
