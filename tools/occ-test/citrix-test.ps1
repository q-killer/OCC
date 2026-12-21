<#
  citrix-test.ps1 - checks the Citrix shared-folder paths (platform.ps1 Get-InsidePath, Get-SharedDrives). Changes nothing.
    powershell -ExecutionPolicy Bypass -File tools\occ-test\citrix-test.ps1        (also run by umbrella-test.ps1)
  Copy and paste is often blocked in Citrix, so text and files go through a folder both sides can see; these are the
  paths the page offers and the agent is told to use. Exit code = failures.
#>
$ErrorActionPreference = 'Stop'
$Kit = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
. (Join-Path $Kit 'openadapt\platform.ps1')
$fails = 0
function Check([string]$what, [bool]$ok, [string]$detail = '') {
    if (-not $ok) { $script:fails++ }
    Write-Host ("  {0}  {1}{2}" -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $what, $(if (-not $ok -and $detail) { "  - $detail" } else { '' }))
}
Write-Host '== where a folder here is seen inside a Citrix session'
$r = Get-InsidePath 'D:\OCC-transfer'
Check 'a folder on this PC: \\Client\D$\OCC-transfer' ($r -eq '\\Client\D$\OCC-transfer') $r
$r = Get-InsidePath 'd:\'
Check 'a whole disk: \\Client\D$' ($r -eq '\\Client\D$') $r
$r = Get-InsidePath 'H:\work' '\\fs01\home\jon'
Check 'a mapped drive: its share' ($r -eq '\\fs01\home\jon\work') $r
$r = Get-InsidePath '\\srv\share\OCC'
Check 'a share: the same path' ($r -eq '\\srv\share\OCC') $r
Check 'nothing: nothing' ((Get-InsidePath '') -eq '')
Write-Host '== the drives the page offers'
$d = $null; $err = ''
try { $d = @(Get-SharedDrives) } catch { $err = $_.Exception.Message }
Check 'Get-SharedDrives does not throw' (-not $err) $err
Check 'each drive has a path, a label and its path inside the session' (@($d | Where-Object { -not $_.path -or -not $_.label -or -not $_.inside }).Count -eq 0) (($d | ForEach-Object { "$($_.path)|$($_.inside)" }) -join ', ')
Check 'this PC''s system drive is offered' (@($d | Where-Object { $_.path -eq "$($env:SystemDrive)\" }).Count -eq 1) (($d | ForEach-Object { $_.path }) -join ', ')
$py = Join-Path $Kit 'openadapt\agent\occ_agent.py'
Check 'the agent works paths out the same way' ((Get-Content $py -Raw) -match "'\\\\\\\\Client\\\\' \+ m\.group\(1\)\.upper\(\) \+ '\$\\\\'")
Write-Host $(if ($fails) { "$fails FAILED" } else { 'ALL PASSED' })
exit $fails
