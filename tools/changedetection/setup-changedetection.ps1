<#
  setup-changedetection.ps1 - add changedetection.io (Apache-2.0, github.com/dgtlmoon/changedetection.io) to the kit.
    powershell -ExecutionPolicy Bypass -File tools\changedetection\setup-changedetection.ps1
    pwsh tools/changedetection/setup-changedetection.ps1 -Force          reinstall
  The "Tell me when a web page changes" task then uses it to read and compare pages. It runs in batch mode:
  check, save, exit. Its web server is never started, so nothing listens on the network.
  About 290MB, in tools/changedetection/site-packages (kept apart from OpenAdapt's packages). No admin needed.
#>
param([switch]$Force)
$ErrorActionPreference = 'Stop'
$Here = $PSScriptRoot
$Kit = Split-Path (Split-Path $Here -Parent) -Parent
. (Join-Path $Kit 'openadapt/platform.ps1')
$Version = '0.70.4'                                   # tested with the kit; change both here and in requirements.txt together
$py = Get-KitPython
if (-not $py) { throw 'No kit Python. Run openadapt\setup-openadapt.ps1 (Windows) or setup-platform.ps1 -OpenAdapt first.' }
$target = Join-Path $Here 'site-packages'
$fullTarget = [IO.Path]::GetFullPath($target)
if (-not $fullTarget.StartsWith([IO.Path]::GetFullPath($Here))) { throw "Refusing to install outside $Here" }

if ((Test-Path (Join-Path $target 'changedetectionio')) -and -not $Force) {
    Write-Host "changedetection.io is already installed ($target). Use -Force to reinstall." -ForegroundColor Green
} else {
    if (Test-Path $target) { Remove-Item -LiteralPath $fullTarget -Recurse -Force }
    Write-Host "Installing changedetection.io $Version into $target ..." -ForegroundColor Cyan
    & $py -m pip install --no-warn-script-location --disable-pip-version-check --target $target --no-deps "changedetection.io==$Version"
    if ($LASTEXITCODE -ne 0) { throw 'pip install changedetection.io failed (see above).' }
    Write-Host 'Installing what it needs (a few minutes) ...' -ForegroundColor Cyan
    Write-Host "  If pip lists 'dependency conflicts' at the end, ignore them: they're about the kit's other Python packages, and this folder is kept apart from those." -ForegroundColor DarkGray
    & $py -m pip install --no-warn-script-location --disable-pip-version-check --target $target -r (Join-Path $Here 'requirements.txt')
    if ($LASTEXITCODE -ne 0) { throw 'pip install of its requirements failed (see above).' }
}

# Smoke test: one batch run against an empty datastore (no URLs, no network), then remove it.
$ds = Join-Path ([IO.Path]::GetTempPath()) ("occ-cd-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$out = & { $ErrorActionPreference = 'Continue'; & $py -I (Join-Path $Here 'cd_run.py') $target -d $ds -C -h 127.0.0.1 -p 0 -b -l ERROR 2>&1 | ForEach-Object { "$_" } }
$rc = $LASTEXITCODE
if ($ds.StartsWith([IO.Path]::GetTempPath()) -and (Test-Path $ds)) { Remove-Item -LiteralPath $ds -Recurse -Force }
if ($rc -eq 0) {
    Write-Host "changedetection.io $Version works. 'Tell me when a web page changes' will use it." -ForegroundColor Green
} else {
    Write-Host "Installed, but it would not start (exit $rc):" -ForegroundColor Red
    $out | Where-Object { $_ -match 'Error|Exception|Traceback' } | Select-Object -Last 8 | ForEach-Object { Write-Host "  $_" }
    Write-Host 'The task keeps using its simple built-in check until this works.'
}
