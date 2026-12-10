<#
  console.ps1 - Open Cruise Control in a terminal: no browser needed. Type a request; the agent works it out here,
  and asks here before anything it can't undo (type y / n, or what to do instead).
    tools\occ-terminal.bat            (or the tray icon's "Open in a terminal")
    console.ps1 -Task "how much space is left on C:"     one request, then it stays open for the next
  Each request is a normal run (logs\agent\<time>-console-...), so the page lists it too. Ready-made tasks: type
  "tasks" (ask.ps1). Enter on an empty line quits.
  Voice (Windows' own speech, offline - voice.ps1): console.ps1 -Voice, or type "voice" to switch it on or off. With
  voice on, it reads its questions and answers aloud and listens for your answers; type "talk" to say a request.
#>
param([string]$Task = '', [switch]$Voice)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agent-run.ps1')
. (Join-Path $PSScriptRoot 'status.ps1')
$Host.UI.RawUI.WindowTitle = 'Open Cruise Control - terminal'
$ver = try { (Get-Content (Join-Path (Split-Path $PSScriptRoot -Parent) 'VERSION') -TotalCount 1).Trim() } catch { '' }
Write-Host "`n  Open Cruise Control $ver - terminal" -ForegroundColor Cyan
Write-Host '  Type what you want done, in your own words. It asks here before anything it can''t undo.' -ForegroundColor DarkGray
Write-Host '  "tasks" = the ready-made tasks.  Empty line = quit.' -ForegroundColor DarkGray
if (-not (Start-KitModelEngine)) { Write-Host '  The model engine (Ollama) is not running and the kit''s copy was not found: run install-occ.bat.' -ForegroundColor Red; Read-Host '  Enter to close' | Out-Null; exit 1 }
$talk = $false
if ($Voice) {
    . (Join-Path $PSScriptRoot 'voice.ps1')
    $v = Test-OccVoice
    if ($v.speak) { $talk = $true; Write-Host "  Voice on: it reads questions and answers aloud$(if ($v.listen) { ', listens for answers, and ""talk"" takes a spoken request' } else { ' (no microphone or speech recognizer found, so answers are typed)' })." -ForegroundColor Magenta }
    else { Write-Host '  Voice: this PC has no Windows voices installed (Settings > Time & language > Speech).' -ForegroundColor Yellow }
}
$why = Get-RestartPending
if ($why) { Write-Host "  Note: Windows is waiting to restart ($why). A restart stops whatever is running." -ForegroundColor Yellow }
while ($true) {
    $req = if ($Task) { $Task } else { Read-Host "`n  OCC" }
    $Task = ''
    $req = "$req".Trim()
    if (-not $req) { break }
    if ($req -eq 'tasks') { & (Join-Path $PSScriptRoot 'ask.ps1'); continue }
    if ($req -eq 'voice') {
        if (-not (Get-Command Test-OccVoice -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'voice.ps1') }
        $talk = -not $talk -and (Test-OccVoice).speak
        Write-Host "  Voice $(if ($talk) { 'on' } else { 'off' })." -ForegroundColor Magenta; continue
    }
    if ($req -eq 'talk') {
        if (-not (Get-Command Invoke-OccListen -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'voice.ps1') }
        Write-Host '  Listening: say what you want done.' -ForegroundColor Magenta
        $heard = Invoke-OccListen 10
        if (-not $heard -or -not $heard.text) { Write-Host '  Didn''t catch that. Type it, or "talk" to try again.' -ForegroundColor Yellow; continue }
        Write-Host "  Heard: $($heard.text)" -ForegroundColor Magenta
        Invoke-OccSay "I heard: $($heard.text). Shall I do it?"
        $ok = Invoke-OccListen 6 @('yes', 'no')
        $typed = if ($ok -and $ok.confidence -ge 0.8) { $ok.text } else { Read-Host '  Do it? (Enter = yes, n = no)' }
        if ("$typed".Trim() -notin '', 'y', 'yes') { Write-Host '  Not run.' -ForegroundColor DarkGray; continue }
        $req = $heard.text
    }
    $dir = New-AgentRun $req 'console'
    $null = Invoke-AgentConsole $dir -Voice:$talk
    $r = Get-AgentResult $dir
    if ($r) { Write-Host "`n  [$($r.outcome)] $($r.answer)" -ForegroundColor $(if ($r.outcome -eq 'done') { 'Green' } else { 'Yellow' }) }
    Write-Host "  (log: $dir)" -ForegroundColor DarkGray
}
