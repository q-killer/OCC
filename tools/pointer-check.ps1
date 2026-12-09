<#
  pointer-check.ps1 - mouse pointer settings that confuse screen reading. No admin.
    & "$env:OCC_KIT\tools\pointer-check.ps1"            report
    ... -Fix                                            turn mouse trails off (the installer and every agent run do this)
    ... -Restore                                        put trails back the way they were before -Fix (Windows' Mouse settings
                                                        do the same: Pointer Options > Display pointer trails)
  Why: with trails on, a screenshot shows the pointer several times along its path, so the model reads ghost pointers,
  and text under them is misread. Windows keeps the setting per user (HKCU\Control Panel\Mouse\MouseTrails: 0 or 1 is
  off, 2-7 is the trail length); SystemParametersInfo changes it at once and saves it. The value before -Fix is kept in
  logs\pointer-trails-before.txt so -Restore can put it back.
#>
param([switch]$Fix, [switch]$Restore, [switch]$Json)
$ErrorActionPreference = 'Stop'
$Kit = Split-Path $PSScriptRoot -Parent
$Saved = Join-Path $Kit 'logs\pointer-trails-before.txt'
if (-not ('Occ.Pointer' -as [type])) {
    Add-Type -Namespace Occ -Name Pointer -MemberDefinition @'
[DllImport("user32.dll", SetLastError = true)] public static extern bool SystemParametersInfo(uint action, uint uiParam, ref int pvParam, uint flags);
[DllImport("user32.dll", SetLastError = true)] public static extern bool SystemParametersInfo(uint action, uint uiParam, IntPtr pvParam, uint flags);
'@
}
function Get-Trails { $v = 0; [void][Occ.Pointer]::SystemParametersInfo(0x5E, 0, [ref]$v, 0); $v }       # SPI_GETMOUSETRAILS
function Set-Trails([int]$n) { [void][Occ.Pointer]::SystemParametersInfo(0x5D, [uint32]$n, [IntPtr]::Zero, 3) }   # SPI_SETMOUSETRAILS, save + broadcast

$before = Get-Trails
$on = $before -gt 1
$msg = if ($on) { "Mouse trails are on (length $before): screenshots show ghost pointers that confuse screen reading." } else { 'Mouse trails are off.' }
if ($Fix -and $on) {
    New-Item -ItemType Directory -Force (Split-Path $Saved) | Out-Null
    Set-Content -LiteralPath $Saved -Value $before
    Set-Trails 0
    $msg = "Mouse trails were on (length $before); turned them off, because screenshots showed ghost pointers. tools\pointer-check.ps1 -Restore puts them back."
} elseif ($Restore) {
    $n = if (Test-Path -LiteralPath $Saved) { [int](Get-Content -LiteralPath $Saved -TotalCount 1) } else { 0 }
    if ($n -gt 1) { Set-Trails $n; Remove-Item -LiteralPath $Saved -Force; $msg = "Mouse trails are back on (length $n)." } else { $msg = 'Nothing to restore: trails were not turned off by this tool.' }
}
$after = Get-Trails
if ($Json) { [ordered]@{ before = $before; after = $after; changed = ($before -ne $after); message = $msg } | ConvertTo-Json -Compress }
else { Write-Host $msg -ForegroundColor $(if ($after -gt 1) { 'Yellow' } else { 'Gray' }) }
