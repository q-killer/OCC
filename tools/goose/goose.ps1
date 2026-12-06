# goose.ps1 - start Goose from the USB on the best model for this PC.
#   goose.bat                       chat session in the current folder
#   goose.bat -Model lfm3:1.7b      force a model
#   goose.bat run -t "..."          anything after the options is passed to goose.exe as-is
param([string]$Model, [ValidateSet('smart_approve', 'approve', 'auto', 'chat')][string]$Mode = 'smart_approve',
      [Parameter(ValueFromRemainingArguments)][string[]]$GooseArgs)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'goose-env.ps1')
if (-not (Test-OllamaUp)) { throw "Ollama isn't answering at $OllamaUrl. Start Ollama (or the kit's portable Ollama) and try again." }
if (-not $Model) { $Model = Get-GooseModel }
$env:GOOSE_MODEL = $Model
$env:GOOSE_MODE = $Mode        # smart_approve: asks before risky commands (deletes, installs); read-only steps just run
Write-Host "Goose $(Split-Path (Split-Path $GooseExe) -Leaf) | model $Model | mode $Mode | data in $env:GOOSE_PATH_ROOT" -ForegroundColor Cyan
if (-not $GooseArgs) { $GooseArgs = @('session', '--with-builtin', 'developer') }
& $GooseExe @GooseArgs
exit $LASTEXITCODE
