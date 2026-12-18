<#
  gpu-fallback-test.ps1 - checks that OCC still picks a model and runs the agent on a PC with no graphics card.
    powershell -ExecutionPolicy Bypass -File tools\occ-test\gpu-fallback-test.ps1        (also run by umbrella-test.ps1)
  Seen 2026-12-18: with the RTX card pulled, the driver's nvidia-smi was still installed and printed an error instead
  of a number; Get-VramGB threw on it and nothing could pick a model. This puts a stand-in nvidia-smi that fails the
  same way first on PATH, and a stand-in Ollama (mock_ollama.py) on 127.0.0.1, then checks the graphics memory check,
  Select-Model and one agent run. Nothing here changes the PC or reaches the network. Exit code = failures.
#>
$ErrorActionPreference = 'Stop'
$Kit = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$tmp = Join-Path $env:TEMP "occ-gpu-test-$PID"; New-Item -ItemType Directory -Force $tmp | Out-Null
$fails = 0
function Check([string]$what, [bool]$ok, [string]$detail = '') {
    if (-not $ok) { $script:fails++ }
    Write-Host ("  {0}  {1}{2}" -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $what, $(if (-not $ok -and $detail) { "  - $detail" } else { '' }))
}
$py = Join-Path $Kit 'openadapt\python\python.exe'; if (-not (Test-Path $py)) { $py = 'python' }
$oldPath = $env:PATH
Remove-Item Env:\OCC_VRAM_GB, Env:\FK_VRAM_GB -ErrorAction SilentlyContinue

# A stand-in nvidia-smi: what the driver prints when its card is gone.
$bin = Join-Path $tmp 'bin'; New-Item -ItemType Directory -Force $bin | Out-Null
$smi = Join-Path $bin 'nvidia-smi.cmd'
function Set-Smi([string[]]$lines, [int]$code) {
    $body = @('@echo off') + @($lines | ForEach-Object { "echo $_" }) + @("exit /b $code")
    Set-Content $smi -Encoding ASCII -Value $body
}
Set-Smi @("NVIDIA-SMI has failed because it couldn't communicate with the NVIDIA driver.") 9
$env:PATH = "$bin;$oldPath"

. (Join-Path $Kit 'openadapt\llm.ps1')            # loads platform.ps1 too

Write-Host '== graphics memory with the card pulled (nvidia-smi still there, printing an error)'
$v = $null; $err = ''
try { $script:FkVram = $null; $v = Get-VramGB } catch { $err = $_.Exception.Message }
Check 'Get-VramGB does not throw' (-not $err) $err
Check 'and reads 0 (models run on the processor)' ($v -eq 0) "got $v"
Set-Smi @('16380') 0
$script:FkVram = $null; $v = Get-VramGB
Check 'a working nvidia-smi reporting 16380 MB reads 16' ($v -eq 16) "got $v"
Set-Smi @('Unable to determine the device handle for GPU0000:01:00.0: Unknown Error') 0
$script:FkVram = $null; $v = try { Get-VramGB } catch { "threw: $($_.Exception.Message)" }
Check 'text that is not a number, even with exit code 0, reads 0' ($v -eq 0) "got $v"
$env:OCC_VRAM_GB = '4'; $script:FkVram = $null; $v = Get-VramGB; Remove-Item Env:\OCC_VRAM_GB
Check 'OCC_VRAM_GB sets it by hand' ($v -eq 4) "got $v"
$s = try { Get-GpuSummary } catch { "threw: $($_.Exception.Message)" }
Check 'Get-GpuSummary gives a line without throwing' ($s -and $s -notmatch '^threw') $s
foreach ($c in @(@('Intel(R) UHD Graphics P630', 'built-in'), @('AMD Radeon(TM) Graphics', 'built-in'), @('Intel(R) Arc(TM) Graphics', 'built-in'),
                 @('NVIDIA GeForce RTX 4060 Ti', 'card'), @('AMD Radeon RX 7800 XT', 'card'), @('Intel(R) Arc(TM) A770 Graphics', 'card'),
                 @('Microsoft Basic Display Adapter', 'none'))) {
    $k = Get-GpuKind $c[0]
    Check "'$($c[0])' is $($c[1])" ($k -eq $c[1]) "got $k"
}

Write-Host '== picking a model, with a stand-in Ollama'
$port = 11498; $url = "http://127.0.0.1:$port"; $log = Join-Path $tmp 'chats.txt'; Set-Content $log '' -Encoding ASCII
$mock = Start-Process $py -ArgumentList @('-X', 'utf8', "`"$(Join-Path $PSScriptRoot 'mock_ollama.py')`"", $port, "`"$log`"") -PassThru -WindowStyle Hidden
try {
    $up = $false
    for ($i = 0; $i -lt 40 -and -not $up; $i++) { Start-Sleep -Milliseconds 250; try { $null = Invoke-RestMethod "$url/api/tags" -TimeoutSec 2; $up = $true } catch { } }
    Check 'the stand-in Ollama answers' $up
    Set-Smi @("NVIDIA-SMI has failed because it couldn't communicate with the NVIDIA driver.") 9
    $script:FkVram = $null
    $m = try { Select-Model -Role planner -Url $url } catch { "threw: $($_.Exception.Message)" }
    Check 'no card: Select-Model picks a small model, not gemma4:12b' ($m -in 'lfm3:1.7b', 'bonsai-2:4b') "got $m"
    $env:OCC_VRAM_GB = '16'; $script:FkVram = $null
    $m = Select-Model -Role planner -Url $url
    Check 'a 16 GB card: gemma4:12b as before' ($m -eq 'gemma4:12b') "got $m"
    Remove-Item Env:\OCC_VRAM_GB; $script:FkVram = $null

    Write-Host '== one agent run, gemma4:12b in settings, no card (the agent asks nvidia-smi itself)'
    $run = Join-Path $tmp 'run'; New-Item -ItemType Directory -Force $run | Out-Null
    $env:FK_OLLAMA = $url
    $args2 = @('-X', 'utf8', "`"$(Join-Path $Kit 'openadapt\agent\occ_agent.py')`"", '--task', '"check nothing"', '--ui', 'page', '--run-dir', "`"$run`"",
               '--ollama', $url, '--approve', 'never', '--model', 'gemma4:12b')
    $p = Start-Process $py -ArgumentList $args2 -PassThru -WindowStyle Hidden -RedirectStandardOutput (Join-Path $tmp 'out.txt') -RedirectStandardError (Join-Path $tmp 'err.txt')
    $null = $p.Handle
    if (-not $p.WaitForExit(120000)) { $p.Kill(); Check 'the agent finished within 2 minutes' $false }
    $used = @(Get-Content $log | Where-Object { $_ })
    Check 'it asked gemma4:e4b, not gemma4:12b' ($used.Count -ge 1 -and ($used | Select-Object -Unique) -join ',' -eq 'gemma4:e4b') ($used -join ',')
    $ev = @(Get-Content (Join-Path $run 'events.jsonl') -ErrorAction SilentlyContinue | ForEach-Object { $_ | ConvertFrom-Json })
    $note = @($ev | Where-Object { $_.kind -eq 'note' -and $_.text -match 'No graphics card' })
    Check 'it said so in plain words' ($note.Count -ge 1) (($ev | ForEach-Object { "$($_.kind): $($_.text)" }) -join ' | ')
    $st = try { Get-Content (Join-Path $run 'state.json') -Raw | ConvertFrom-Json } catch { $null }
    Check 'the run finished and records where the model ran' ($st -and $st.outcome -eq 'done' -and $st.ran_on -eq 'cpu') "$(if ($st) { "$($st.outcome) / $($st.ran_on)" } else { (Get-Content (Join-Path $tmp 'err.txt') -Raw) })"
} finally {
    if ($mock -and -not $mock.HasExited) { $mock.Kill() }
    $env:PATH = $oldPath
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host $(if ($fails) { "$fails FAILED" } else { 'ALL PASSED' })
exit $fails
