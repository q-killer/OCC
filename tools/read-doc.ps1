<#
  read-doc.ps1 - read a document (PDF, Word, Excel, PowerPoint, CSV, HTML, .eml, scans/photos with OCR) and show its
  text, the value next to a label, or where a word appears. Read-only. A named-argument front end to office.ps1,
  for the ready-made task "Read a document".
    powershell -ExecutionPolicy Bypass -File tools\read-doc.ps1 -File C:\x\invoice.pdf [-Label "Invoice No"] [-Find "PO"]
#>
param([Parameter(Mandatory)][string]$File, [string]$Label, [string]$Find)
$office = Join-Path $PSScriptRoot 'office.ps1'
& $office info $File
if ($Label) { Write-Host "`nValue next to '$Label':" -ForegroundColor Cyan; & $office value $File $Label }
if ($Find) { Write-Host "`nWhere '$Find' appears:" -ForegroundColor Cyan; & $office find $File $Find }
if (-not $Label -and -not $Find) { Write-Host "`nText:" -ForegroundColor Cyan; & $office text $File }
