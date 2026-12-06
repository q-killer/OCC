<#
  setup-cad.ps1 - add CadQuery (parametric CAD in Python, exports STL and STEP) to the kit's Python.
    powershell -ExecutionPolicy Bypass -File tools\cad\setup-cad.ps1
  About 300MB (the OpenCascade geometry kernel). Then compare models: tools\cad\cad-bench.ps1
#>
$ErrorActionPreference = 'Stop'
$Kit = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
. (Join-Path $Kit 'openadapt/platform.ps1')
$py = Get-KitPython
if (-not $py) { throw 'No kit Python. Run openadapt\setup-openadapt.ps1 (Windows) or setup-platform.ps1 -OpenAdapt first.' }
$start = Get-Date
Write-Host "Installing CadQuery into $py ..." -ForegroundColor Cyan
& $py -m pip install --upgrade --no-warn-script-location cadquery
if ($LASTEXITCODE -ne 0) { throw 'pip install cadquery failed (see above).' }
$v = & { $ErrorActionPreference = 'Continue'; & $py -c "import cadquery as cq; print(cq.__version__); cq.Workplane().box(1,1,1).val().Volume()" 2>&1 | ForEach-Object { "$_" } }
if ($LASTEXITCODE -eq 0) { Write-Host "CadQuery $($v[0]) works." -ForegroundColor Green; return }
Write-Host "CadQuery installed but won't load: $($v -join ' ')" -ForegroundColor Red
if ((Get-KitPlatform).IsWindows) {
    try {
        $ev = Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-CodeIntegrity/Operational'; StartTime = $start } -ErrorAction Stop | Where-Object { $_.Id -in 3033, 3077, 3089 } | Select-Object -First 3
        if ($ev) { Write-Host 'Windows blocked part of it (Smart App Control / Code Integrity):'; $ev | ForEach-Object { Write-Host "  [$($_.Id)] $($_.Message.Split("`n")[0])" } }
    } catch { }
}
