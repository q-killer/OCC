<#
  print-part.ps1 - send sliced G-code to the printer and start it. Physical and not undoable, so:
  ask.ps1 needs YES, this script checks the printer is idle, and you confirm the bed is clear.
  Supports OctoPrint and Klipper/Moonraker (set in skills\printer.json). Bambu: use Bambu Studio or the MCP 3D printer server.

    .\print-part.ps1                  (newest .gcode in logs\parts)
    .\print-part.ps1 -File C:\path\part.gcode
#>
param(
    [string]$File,
    [string]$PartsDir = (Join-Path $PSScriptRoot '..\logs\parts'),
    [switch]$UploadOnly
)
$ErrorActionPreference = 'Stop'
$cfgFile = Join-Path $PSScriptRoot 'printer.json'
if (-not (Test-Path $cfgFile)) { throw 'No skills\printer.json. Copy printer.example.json to printer.json and fill in your printer.' }
$cfg = Get-Content $cfgFile -Raw | ConvertFrom-Json
$p = $cfg.printer
if (-not $p -or -not $p.type -or -not $p.host) { throw 'printer.json needs "printer": { "type": "octoprint" or "moonraker", "host": "192.168.x.x", ... }' }

if (-not $File) {
    $File = Get-ChildItem $PartsDir -Filter *.gcode -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName
    if (-not $File) { throw "No .gcode in $PartsDir. Make and slice a part first." }
}
if (-not (Test-Path $File)) { throw "Not found: $File" }
$age = (Get-Date) - (Get-Item $File).LastWriteTime
$base = if ($p.host -match '^https?://') { $p.host.TrimEnd('/') } else { "http://$($p.host)" }
$curl = (Get-Command curl.exe -ErrorAction SilentlyContinue).Source; if (-not $curl) { $curl = (Get-Command curl -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source }

# ---- is the printer idle? -----------------------------------------------------------------------
switch ($p.type) {
    'octoprint' {
        $h = @{ 'X-Api-Key' = [string]$p.api_key }
        $st = Invoke-RestMethod "$base/api/printer" -Headers $h -TimeoutSec 10
        $state = $st.state.text
        if (-not $st.state.flags.ready -or $st.state.flags.printing) { throw "Printer isn't ready (state: $state). Nothing was sent." }
        $temps = "bed $($st.temperature.bed.actual)C, nozzle $($st.temperature.tool0.actual)C"
    }
    'moonraker' {
        $q = Invoke-RestMethod "$base/printer/objects/query?print_stats&heater_bed&extruder" -TimeoutSec 10
        $state = $q.result.status.print_stats.state
        if ($state -in 'printing', 'paused') { throw "Printer is busy (state: $state). Nothing was sent." }
        $temps = "bed $([math]::Round($q.result.status.heater_bed.temperature))C, nozzle $([math]::Round($q.result.status.extruder.temperature))C"
    }
    default { throw "Printer type '$($p.type)' isn't supported here (octoprint or moonraker)." }
}

Write-Host "`nPRINT" -ForegroundColor Cyan
Write-Host "  File:     $(Split-Path $File -Leaf)  (made $([int]$age.TotalMinutes) min ago)"
$g = Get-Content $File -Tail 400 | Out-String
if ($g -match 'estimated printing time[^=]*=\s*(.+)') { Write-Host "  Time:     $($Matches[1].Trim())" }
if ($g -match 'filament used \[g\]\s*=\s*([\d.]+)') { Write-Host "  Filament: $($Matches[1]) g" }
Write-Host "  Printer:  $($p.type) at $base - $state, $temps"
if (-not $UploadOnly -and $env:FK_APPROVE -ne 'none') {
    if ((Read-Host 'Bed clear, right filament loaded, someone nearby? Type CLEAR to start') -ne 'CLEAR') { Write-Host 'Not started. Nothing was sent.'; return }
}
$start = if ($UploadOnly) { 'false' } else { 'true' }

# curl.exe ships with Windows 10+ and handles the file upload on any PowerShell version.
$ErrorActionPreference = 'Continue'          # curl's progress/errors on stderr must not abort (Windows PowerShell 5.1)
$out = switch ($p.type) {
    'octoprint' { & $curl -s -S -f -H "X-Api-Key: $($p.api_key)" -F "file=@$File" -F "select=true" -F "print=$start" "$base/api/files/local" 2>&1 }
    'moonraker' { & $curl -s -S -f -F "file=@$File" -F "print=$start" "$base/server/files/upload" 2>&1 }
}
if ($LASTEXITCODE -ne 0) { throw "Upload failed: $out" }
Write-Host $(if ($UploadOnly) { 'Uploaded (not started).' } else { 'Uploaded and started. Watch the first layer.' }) -ForegroundColor Green
