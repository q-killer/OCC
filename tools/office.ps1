<#
  office.ps1 - run office.py (PDF, Word, Excel, PowerPoint and more) on the kit's own Python. Same arguments:
    & "$env:OCC_KIT\tools\office.ps1" text "C:\scans\invoice.pdf"
    & "$env:OCC_KIT\tools\office.ps1" value "C:\x\form.pdf" "Invoice No"
    & "$env:OCC_KIT\tools\office.ps1" help
  First time on a PC: tools\setup-office.ps1 (installs the libraries into the kit's Python; online, no admin).
#>
$kit = Split-Path $PSScriptRoot -Parent
. (Join-Path $kit 'openadapt\platform.ps1')
$py = Get-KitPython
if (-not $py) { $py = (Get-Command python3, python -ErrorAction SilentlyContinue | Select-Object -First 1).Source }
if (-not $py) { throw 'No Python found: run openadapt\setup-openadapt.ps1 (the kit''s own Python, no admin).' }
& $py -X utf8 (Join-Path $PSScriptRoot 'office.py') @args
exit $LASTEXITCODE
