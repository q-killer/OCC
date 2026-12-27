<#
  umbrella-test.ps1 - the release check: everything that can be tested without a person, in one run. No admin.
    powershell -ExecutionPolicy Bypass -File tools\occ-test\umbrella-test.ps1            (or tools\umbrella-test.bat)
    ... -Android -AndroidDir Q:\OCC-android      also build the Android app (needs tools\android\setup-android-build.ps1)
    ... -Bench                                   also run the everyday-request bench (tools\occ-test.bat, ~30-60 min)
    ... -NoScreen                                skip test-all's screen self-test (it opens a window and moves the mouse)
    ... -Static                                  only the checks that need no install, model or screen (what GitHub
                                                 runs on every push: .github\workflows\release-check.yml)
  Checks, in order: every PowerShell file parses, and is ASCII or UTF-8 with a BOM (Windows PowerShell 5.1 misreads
  anything else); every Python file compiles; the agent's guard tests (guards_test.py); restart handling
  (restart-test.ps1); the kit matches MANIFEST.txt; the functional checks of tools\test-all.ps1 -Quick (this computer,
  field reports, files, watcher, screen, page watching, game demo); the read-only tools answer (pointer-check,
  qbt-qos -Show, status.ps1 -Json); optionally the Android build and the bench. test-all.ps1 is the functional half;
  this adds the static half and the release-only parts.
  Read-only apart from logs\ (and the Android build output). Result: logs\umbrella-test.txt; exit code = failures.
#>
param([switch]$Static, [switch]$NoScreen, [switch]$Android, [string]$AndroidDir = (Join-Path $env:LOCALAPPDATA 'OCC-android'), [switch]$Bench)
$ErrorActionPreference = 'Continue'
$Kit = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$out = Join-Path $Kit 'logs\umbrella-test.txt'; New-Item -ItemType Directory -Force (Split-Path $out) | Out-Null
Set-Content $out "OCC umbrella test $(Get-Date)  kit $(Get-Content (Join-Path $Kit 'VERSION') -ErrorAction SilentlyContinue)  $Kit"
$script:fails = 0
function Result([string]$name, [bool]$ok, [string]$detail = '') {
    if (-not $ok) { $script:fails++ }
    $line = '  {0,-4}  {1,-34} {2}' -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $name, $detail
    Write-Host $line -ForegroundColor $(if ($ok) { 'Green' } else { 'Red' }); Add-Content $out $line
}
function Section([string]$t) { Write-Host "== $t"; Add-Content $out "== $t" }
$skip = '\\(python|node|bin|ollama|models|logs|backups|downloads|android\\app\\build|\.gradle|node_modules)\\'
$py = Join-Path $Kit 'openadapt\python\python.exe'; if (-not (Test-Path $py)) { $py = 'python' }

Section 'PowerShell files parse'
$ps = Get-ChildItem $Kit -Recurse -Include *.ps1, *.psm1 -File -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notmatch $skip }
$bad = foreach ($f in $ps) {
    $tok = $null; $err = $null
    [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tok, [ref]$err)
    foreach ($e in $err) { "$($f.FullName.Substring($Kit.Length + 1)):$($e.Extent.StartLineNumber) $($e.Message)" }
}
Result "$($ps.Count) PowerShell files" (-not $bad) $(if ($bad) { ($bad | Select-Object -First 5) -join ' | ' })
# Windows PowerShell 5.1 reads a file without a BOM as ANSI: non-ASCII text then turns into other characters, and a
# few of them (curly quotes) end strings early. So such files must be plain ASCII or carry a UTF-8 BOM.
$enc = foreach ($f in $ps) {
    $b = [IO.File]::ReadAllBytes($f.FullName)
    $bom = $b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF
    if (-not $bom -and ($b | Where-Object { $_ -gt 127 } | Select-Object -First 1)) { $f.FullName.Substring($Kit.Length + 1) }
}
Result 'ASCII or UTF-8 with BOM' (-not $enc) $(if ($enc) { 'non-ASCII without a BOM: ' + ($enc -join ', ') })

Section 'Python files compile'
$pyf = Get-ChildItem $Kit -Recurse -Filter *.py -File -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notmatch $skip }
$chk = Join-Path $env:TEMP 'occ-pycompile.py'   # a file, not -c: Windows PowerShell mangles quotes in native arguments
Set-Content $chk -Encoding ASCII -Value @(
    'import py_compile, sys', 'bad = []', 'for f in sys.argv[1:]:',
    '    try: py_compile.compile(f, doraise=True, cfile=None)', '    except Exception as e: bad.append(str(e).splitlines()[0])',
    'print(" | ".join(bad[:3])); sys.exit(1 if bad else 0)')
$res = & $py -X utf8 $chk @($pyf.FullName) 2>&1
Remove-Item $chk -ErrorAction SilentlyContinue
Result "$($pyf.Count) Python files" ($LASTEXITCODE -eq 0) "$res"

Section 'Agent guard tests'
$res = & $py -X utf8 (Join-Path $PSScriptRoot 'guards_test.py') 2>&1
$res | Where-Object { $_ -match 'FAIL' } | ForEach-Object { Add-Content $out "      $_" }
Result 'guards_test.py' ($LASTEXITCODE -eq 0) (($res | Select-Object -Last 1) -join '')

Section 'Restart handling (restart-test.ps1)'
$res = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'restart-test.ps1') 2>&1
$res | Where-Object { "$_" -match 'FAIL' } | ForEach-Object { Add-Content $out "      $_" }
Result 'restart-test.ps1' ($LASTEXITCODE -eq 0) (($res | Select-Object -Last 1) -join '')

Section 'No graphics card (gpu-fallback-test.ps1)'
$res = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'gpu-fallback-test.ps1') 2>&1
$res | Where-Object { "$_" -match 'FAIL' } | ForEach-Object { Add-Content $out "      $_" }
Result 'gpu-fallback-test.ps1' ($LASTEXITCODE -eq 0) (($res | Select-Object -Last 1) -join '')

Section 'Models brought over, not downloaded again (models-move-test.ps1)'
$res = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'models-move-test.ps1') 2>&1
$res | Where-Object { "$_" -match 'FAIL' } | ForEach-Object { Add-Content $out "      $_" }
Result 'models-move-test.ps1' ($LASTEXITCODE -eq 0) (($res | Select-Object -Last 1) -join '')

Section 'Updates while the PC is idle (idle-update-test.ps1)'
$res = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'idle-update-test.ps1') 2>&1
$res | ForEach-Object { Write-Host "    $_" }
Result 'idle-update-test.ps1' ($LASTEXITCODE -eq 0) (($res | Select-Object -Last 1) -join '')

Section 'Citrix shared folder (citrix-test.ps1)'
$res = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'citrix-test.ps1') 2>&1
$res | Where-Object { "$_" -match 'FAIL' } | ForEach-Object { Add-Content $out "      $_" }
Result 'citrix-test.ps1' ($LASTEXITCODE -eq 0) (($res | Select-Object -Last 1) -join '')

Section 'Kit matches MANIFEST.txt'
$res = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Kit 'tools\manifest.ps1') -Verify 2>&1
$res | Where-Object { $_ -match 'CHANGED|MISSING|ADDED' } | Select-Object -First 15 | ForEach-Object { Add-Content $out "      $_" }
Result 'manifest -Verify' ($LASTEXITCODE -eq 0) (($res | Select-Object -Last 1) -join '')

if (-not $Static) {
Section 'Functional checks (tools\test-all.ps1 -Quick)'
$ta = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $Kit 'tools\test-all.ps1'), '-Quick')
if ($NoScreen) { $ta += '-NoScreen' }
$res = & powershell @ta 2>&1 | ForEach-Object { "$_" }
$sum = @($res | Where-Object { $_ -cmatch '^(PASS|CHECK)\s' })   # case-sensitive: the table's header row says "Check"
$sum | ForEach-Object { Add-Content $out "      $_" }
foreach ($line in $sum) { Result ('test-all: ' + ($line -replace '^(PASS|CHECK)\s+', '' -replace '\s{2,}.*$', '')) ($line -match '^PASS') }
if (-not $sum) { Result 'tools\test-all.ps1' $false 'no summary (see its output)' }

Section 'Read-only tools answer'
$j = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Kit 'tools\pointer-check.ps1') -Json 2>&1 | Select-Object -Last 1
$ok = try { $null -ne ($j | ConvertFrom-Json).after } catch { $false }
Result 'pointer-check.ps1 -Json' $ok "$j"
$j = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Kit 'openadapt\status.ps1') -Json 2>&1 | Select-Object -Last 1
$ok = try { $null -ne ($j | ConvertFrom-Json).version } catch { $false }
Result 'status.ps1 -Json' $ok "$j"
if (Test-Path (Join-Path $env:APPDATA 'qBittorrent\qBittorrent.ini')) {
    $res = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Kit 'tools\qbt-qos.ps1') -Show 2>&1
    Result 'qbt-qos.ps1 -Show' ($LASTEXITCODE -eq 0 -and ($res -match 'GlobalUPSpeedLimit')) (($res -match 'GlobalUPSpeedLimit') -join '').Trim()
}

}   # not -Static

if ($Android -and -not $Static) {
    Section 'Android app builds'
    $res = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Kit 'tools\android\build-apk.ps1') -Dir $AndroidDir 2>&1
    $built = @($res | Where-Object { "$_" -match '^Built ' }) | Select-Object -Last 1
    Result 'build-apk.ps1' ($LASTEXITCODE -eq 0 -and $built) $(if ($built) { "$built" } else { 'see logs\android-build.txt' })
}

if ($Bench -and -not $Static) {
    Section 'Everyday-request bench (occ_test.py)'
    $res = & $py -X utf8 (Join-Path $PSScriptRoot 'occ_test.py') 2>&1
    $res | Select-Object -Last 12 | ForEach-Object { Add-Content $out "      $_" }
    Result 'occ_test.py' ($LASTEXITCODE -eq 0) 'details in tools\occ-test\results'
}

$sum = if ($script:fails) { "$($script:fails) FAILED" } else { 'ALL PASSED' }
Add-Content $out $sum; Write-Host $sum -ForegroundColor $(if ($script:fails) { 'Red' } else { 'Green' })
exit $script:fails
