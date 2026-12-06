# goose-env.ps1 - dot-sourced by goose.ps1 and test-goose.ps1. Points Goose at this folder and the local Ollama.
$script:GooseRoot = $PSScriptRoot
. (Join-Path $GooseRoot '../../openadapt/platform.ps1')
# Windows: setup-goose.ps1 records the exe in current.txt. Any system: setup-platform.ps1 puts it in bin/<system>/goose/.
$cur = Join-Path $GooseRoot 'current.txt'
$script:GooseExe = if ((Get-KitPlatform).IsWindows -and (Test-Path $cur)) { Join-Path $GooseRoot ((Get-Content $cur -Raw).Trim()) } else { Find-KitExe 'goose' }
if (-not $GooseExe -or -not (Test-Path $GooseExe)) { throw "Goose isn't on the stick for $((Get-KitPlatform).Key). Run setup-platform.ps1 (or tools/goose/setup-goose.ps1 on Windows)." }

# Portable: config, sessions, logs and memory all live under tools\goose\home (config\, data\, state\), not %APPDATA%.
$env:GOOSE_PATH_ROOT = Join-Path $GooseRoot 'home'
$env:GOOSE_PROVIDER = 'ollama'
if (-not $env:OLLAMA_HOST) { $env:OLLAMA_HOST = 'http://127.0.0.1:11434' }
$env:GOOSE_DISABLE_KEYRING = '1'          # Ollama needs no key; keep Goose out of the client's Credential Manager
$env:GOOSE_TELEMETRY_ENABLED = 'false'
if (-not $env:GOOSE_CONTEXT_LIMIT) { $env:GOOSE_CONTEXT_LIMIT = '32768' }   # Goose compacts before Ollama's 32K window overflows
$script:OllamaUrl = $env:OLLAMA_HOST

# Same model choice as the rest of the kit (best installed model that fits this PC).
. (Join-Path $GooseRoot '..\..\openadapt\llm.ps1')
function Get-GooseModel { Select-Model -Role coder -Url $script:OllamaUrl }

function Test-OllamaUp {
    try { Invoke-RestMethod "$script:OllamaUrl/api/tags" -TimeoutSec 5 | Out-Null; $true } catch { $false }
}
