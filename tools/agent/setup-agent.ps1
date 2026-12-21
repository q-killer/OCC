<#
  setup-agent.ps1 - a model that can see the screen, for the agent (openadapt\agent\occ_agent.py). No admin needed.
    powershell -ExecutionPolicy Bypass -File tools\agent\setup-agent.ps1
    ... -Model qwen3-vl:4b     choose the model      ... -SelfTest     also check seeing and clicking on this PC (uses Notepad)
  Seeing and using the screen needs nothing installed: openadapt\hands.ps1 uses Windows' own UI Automation (names of
  buttons and fields), SendInput (mouse and keys), screenshots and the Windows OCR engine (text in pictures: Citrix,
  remote desktops). This only adds a local model that can look at images, picked for this PC (from ollama.com, through
  the running model engine): qwen3-vl:8b with 8 GB+ graphics memory, otherwise qwen3-vl:4b, or qwen3-vl:2b on small
  PCs. Without one, the agent works from the element names and the text read off the screen.
#>
param([string]$Model, [switch]$NoModel, [switch]$SelfTest)
$ErrorActionPreference = 'Stop'
$Kit = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
. (Join-Path $Kit 'openadapt/platform.ps1')
function Say([string]$What, [bool]$Ok, [string]$Detail) { Write-Host ("  {0,-22} {1,-5} {2}" -f $What, $(if ($Ok) { 'OK' } else { 'NO' }), $Detail) -ForegroundColor $(if ($Ok) { 'Green' } else { 'Yellow' }) }
if (-not (Get-KitPlatform).IsWindows) { throw 'Seeing and using the screen works on Windows.' }
if ($SelfTest) {
    & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Kit 'openadapt\hands.ps1') -SelfTest
}

# ---- a model that can see the screen ------------------------------------------------------------------------------
if ($NoModel) { Say 'Model' $true 'skipped (-NoModel)'; exit 0 }
$vram = Get-VramGB; $ram = Get-RamGB
if (-not $Model) {
    $Model = if ($vram -ge 8) { 'qwen3-vl:8b-instruct' } elseif ($vram -ge 4 -or $ram -ge 12) { 'qwen3-vl:4b-instruct' } else { 'qwen3-vl:2b-instruct' }   # -instruct: no long thinking first
}
$url = if ($env:FK_OLLAMA) { $env:FK_OLLAMA } else { 'http://127.0.0.1:11434' }
$tags = try { @((Invoke-RestMethod "$url/api/tags" -TimeoutSec 5).models | ForEach-Object { $_.name }) } catch { $null }
if ($null -eq $tags) { Say 'Model' $false "the model engine isn't running: open Open Cruise Control, then run this again (or Setup > Add-ons)."; exit 1 }
if ($tags -contains $Model -or $tags -contains "$Model`:latest") { Say 'Model' $true "$Model (already here)"; exit 0 }
$ollama = Find-KitExe 'ollama'
if (-not $ollama) { Say 'Model' $false 'no Ollama program found (setup-platform.ps1 -Only ollama)'; exit 1 }
Write-Host "Downloading $Model for this PC ($vram GB graphics memory, $ram GB RAM) ..." -ForegroundColor Cyan
$env:OLLAMA_HOST = ([Uri]$url).Authority
& { $ErrorActionPreference = 'Continue'; & $ollama pull $Model }
Say 'Model' ($LASTEXITCODE -eq 0) $(if ($LASTEXITCODE -eq 0) { "$Model (sees the screen)" } else { "pull failed (exit $LASTEXITCODE); it will use your text model instead" })
Write-Host "`nReady. Ask for anything in Open Cruise Control's window; it looks at the screen when it needs to." -ForegroundColor Cyan
