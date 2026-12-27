<#
  idle-update-test.ps1 - checks the update that runs when nobody is using the PC (update.ps1 -Idle, asked 2026-12-27).
  On two copies of this kit in a temp folder, from a local zip (no internet): when it waits, an update that works, an
  update whose new version does not start (the old files come back, and that version is skipped from then on), the
  newest-release channel, and the hourly scheduled task. Removes what it made.
    powershell -ExecutionPolicy Bypass -File tools\occ-test\idle-update-test.ps1        (also run by umbrella-test.ps1)
  Exit code = failures.
#>
$ErrorActionPreference = 'Stop'
$Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$tmp = Join-Path $env:TEMP "occ-idle-test-$PID"; New-Item -ItemType Directory -Force $tmp | Out-Null
$fails = 0
function Check([string]$what, [bool]$ok, [string]$detail = '') {
    if (-not $ok) { $script:fails++ }
    Write-Host ("  {0}  {1}{2}" -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $what, $(if (-not $ok -and $detail) { "  - $detail" } else { '' }))
}
function Copy-Kit([string]$to) {
    New-Item -ItemType Directory -Force $to | Out-Null
    Get-ChildItem $Repo -Force | Where-Object { $_.Name -notin '.git', '.github' } | ForEach-Object { Copy-Item $_.FullName (Join-Path $to $_.Name) -Recurse -Force }
    foreach ($d in 'openadapt\logs', 'openadapt\python', '_backup') { Remove-Item (Join-Path $to $d) -Recurse -Force -ErrorAction SilentlyContinue }
}
# A kit "release": its VERSION set, its MANIFEST.txt hashes made to match, zipped with the kit at the zip's top.
function New-Release([string]$dir, [string]$ver, [string]$zip) {
    [IO.File]::WriteAllText((Join-Path $dir 'VERSION'), $ver)
    $m = Join-Path $dir 'MANIFEST.txt'
    $out = foreach ($l in Get-Content $m -Encoding UTF8) {
        $p = $l -split "`t"
        if ($p.Count -ge 4 -and $p[0] -match '^[0-9a-f]{64}$' -and (Test-Path -LiteralPath (Join-Path $dir $p[2]))) {
            $f = Join-Path $dir $p[2]; $p[0] = (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLower(); $p[1] = (Get-Item -LiteralPath $f).Length; $p -join "`t"
        } else { $l }
    }
    [IO.File]::WriteAllText($m, ($out -join "`n"), (New-Object Text.UTF8Encoding($false)))
    if (Test-Path $zip) { Remove-Item $zip }
    Compress-Archive -Path (Join-Path $dir '*') -DestinationPath $zip
}
function Set-Updates([string]$kit, $u) {
    $f = Join-Path $kit 'openadapt\settings.json'
    $all = if (Test-Path $f) { Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{} }
    $all | Add-Member -NotePropertyName updates -NotePropertyValue ([pscustomobject]$u) -Force
    [IO.File]::WriteAllText($f, ($all | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
}
function Invoke-Idle([string]$kit) {
    $env:OCC_UPDATE_TEST = '1'; $env:OCC_NO_SCHEDULE = '1'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $kit 'openadapt\update.ps1') -Idle -IdleMinutes 0 2>&1
    @($o) -join "`n"
}
function Read-J([string]$f) { if (Test-Path $f) { Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } }
function Ver([string]$kit) { (Get-Content (Join-Path $kit 'VERSION') -TotalCount 1).Trim() }

try {
    Write-Host '== when it waits (Test-UpdateWindow)'
    . (Join-Path $Repo 'openadapt\update.ps1')
    $cfg = [pscustomobject]@{ auto = $true; on_battery = $false; blocked = $false }
    Check 'idle 30 min, plugged in, nothing running: go' ((Test-UpdateWindow $cfg 30 $false @() 20) -eq '')
    Check 'idle 5 min: waits (the PC is in use)' ((Test-UpdateWindow $cfg 5 $false @() 20) -like '*in use*')
    Check 'a task running: waits' ((Test-UpdateWindow $cfg 60 $false @('occ_agent.py') 20) -like '*busy*occ_agent.py*')
    Check 'on battery: waits' ((Test-UpdateWindow $cfg 60 $true @() 20) -eq 'on battery')
    Check '...unless on_battery is set' ((Test-UpdateWindow ([pscustomobject]@{ auto = $true; on_battery = $true; blocked = $false }) 60 $true @() 20) -eq '')
    Check 'auto off: never' ((Test-UpdateWindow ([pscustomobject]@{ auto = $false; on_battery = $false; blocked = $false }) 60 $false @() 20) -like '*off*')
    Check 'policy "updates": false: never' ((Test-UpdateWindow ([pscustomobject]@{ auto = $true; on_battery = $false; blocked = $true }) 60 $false @() 20) -like '*policy*')
    $im = Get-IdleMinutes
    Check 'the idle count reads (or says it cannot, -1, with no one signed in)' ($im -ge 0 -or $im -eq -1) "$im"
    Check 'the kit as it is starts (Test-KitStarts)' ((Test-KitStarts $Repo) -eq '') (Test-KitStarts $Repo)

    Write-Host '== the newest-release channel'
    $rel = Join-Path $tmp 'release.json'
    [IO.File]::WriteAllText($rel, '{"tag_name":"v99.0.2","html_url":"https://github.com/q-killer/OCC/releases/tag/v99.0.2","zipball_url":"https://api.github.com/x","assets":[{"name":"notes.txt","browser_download_url":"n"},{"name":"OCC-99.0.2.zip","browser_download_url":"https://github.com/q-killer/OCC/releases/download/v99.0.2/OCC-99.0.2.zip"}]}')
    $ri = Get-ReleaseInfo ([pscustomobject]@{ release_api = $rel })
    Check 'its version comes from the tag (v99.0.2 = 99.0.2)' ($ri.version -eq '99.0.2') $ri.version
    Check 'and its zip is the release''s own zip' ($ri.zip -like '*/OCC-99.0.2.zip') $ri.zip
    [IO.File]::WriteAllText($rel, '{"tag_name":"v0.001-beta","assets":[]}')
    $e = try { Get-ReleaseInfo ([pscustomobject]@{ release_api = $rel }); '' } catch { $_.Exception.Message }
    Check 'a tag that is not a version (v0.001-beta) is refused, not guessed' ($e -like '*not a version*') $e

    Write-Host '== an update while idle, from a local zip'
    $A = Join-Path $tmp 'A'; $B = Join-Path $tmp 'B'
    Copy-Kit $A; Copy-Kit $B
    [IO.File]::WriteAllText((Join-Path $A 'VERSION'), '7.0.0')
    $zipB = Join-Path $tmp 'b.zip'; New-Release $B '99.0.0' $zipB
    [IO.File]::WriteAllText((Join-Path $tmp 'b.txt'), '99.0.0')
    Set-Updates $A @{ auto = $false; version_url = (Join-Path $tmp 'b.txt'); zip_url = $zipB }
    $o = Invoke-Idle $A
    Check 'auto off: nothing happens' ((Ver $A) -eq '7.0.0' -and (Read-J (Join-Path $A 'openadapt\logs\update-idle.json')).result -like 'waiting*off*') $o
    Set-Updates $A @{ auto = $true; version_url = (Join-Path $tmp 'b.txt'); zip_url = $zipB }
    $o = Invoke-Idle $A
    $n = Read-J (Join-Path $A 'openadapt\logs\update-notice.json')
    Check 'auto on and idle: it updates (7.0.0 -> 99.0.0)' ((Ver $A) -eq '99.0.0') (($o -split "`n") | Select-Object -Last 8) -join ' | '
    Check '...and leaves a notice for the tray and the page' ($n -and $n.outcome -eq 'updated' -and -not $n.seen -and $n.from -eq '7.0.0' -and $n.to -eq '99.0.0') ($n | ConvertTo-Json -Compress)
    Check '...and a copy of the old files' (@(Get-ChildItem (Join-Path $A '_backup') -Directory -ErrorAction SilentlyContinue | Where-Object Name -like '7.0.0-*').Count -eq 1)
    Check '...and it is written in update.log' ((Get-Content (Join-Path $A 'openadapt\logs\update.log') -Raw) -match 'idle update: updated')
    $o = Invoke-Idle $A
    Check 'run again: up to date, nothing done' ((Read-J (Join-Path $A 'openadapt\logs\update-idle.json')).result -like 'up to date*') $o

    Write-Host '== a new version that does not start: the old files come back'
    $C = Join-Path $tmp 'C'; Copy-Kit $C
    Add-Content (Join-Path $C 'openadapt\status.ps1') "`nfunction Broken {" -Encoding ASCII       # a script that no longer parses
    $zipC = Join-Path $tmp 'c.zip'; New-Release $C '99.0.1' $zipC
    [IO.File]::WriteAllText((Join-Path $tmp 'c.txt'), '99.0.1')
    Set-Updates $A @{ auto = $true; version_url = (Join-Path $tmp 'c.txt'); zip_url = $zipC }
    Remove-Item (Join-Path $A 'openadapt\logs\update.json') -ErrorAction SilentlyContinue       # ask again now, not in 20 hours
    $o = Invoke-Idle $A
    $n = Read-J (Join-Path $A 'openadapt\logs\update-notice.json')
    $s = Read-J (Join-Path $A 'openadapt\logs\update-idle.json')
    Check 'the broken 99.0.1 is put back to 99.0.0' ((Ver $A) -eq '99.0.0') "$(Ver $A) | $((($o -split "`n") | Select-Object -Last 6) -join ' | ')"
    Check '...the script that broke is the old one again' ((Test-KitStarts $A) -eq '') (Test-KitStarts $A)
    Check '...the notice says why' ($n.outcome -eq 'rolled_back' -and $n.message -like '*status.ps1*') ($n | ConvertTo-Json -Compress)
    Check '...and 99.0.1 is skipped from then on' ($s.skip_version -eq '99.0.1') ($s | ConvertTo-Json -Compress)
    $o = Invoke-Idle $A
    Check 'run again: it does not try 99.0.1 again' ((Ver $A) -eq '99.0.0' -and (Read-J (Join-Path $A 'openadapt\logs\update-idle.json')).result -like 'skipping 99.0.1*') $o

    Write-Host '== the hourly scheduled task'
    Set-Updates $A @{ auto = $true }
    $env:OCC_NO_SCHEDULE = ''
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $A 'openadapt\update.ps1') -Schedule 2>&1
    $t = @(Get-ScheduledTask -TaskPath '\OCC\' -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like 'Update OCC when idle*' -and $_.Actions[0].Arguments -like "*occ-idle-test-$PID*" })
    Check '-Schedule makes it, in \OCC\' ($t.Count -eq 1) "$o"
    if ($t) {
        Check '...every hour, waiting for a PC that was off, never waking one' ($t[0].Triggers[0].Repetition.Interval -eq 'PT1H' -and $t[0].Settings.StartWhenAvailable -and -not $t[0].Settings.WakeToRun)
        Check '...and it runs update.ps1 -Idle' ($t[0].Actions[0].Arguments -like '*update.ps1*-Idle*')
    }
    Set-Updates $A @{ auto = $false }
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $A 'openadapt\update.ps1') -Schedule 2>&1
    $t = @(Get-ScheduledTask -TaskPath '\OCC\' -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like 'Update OCC when idle*' -and $_.Actions[0].Arguments -like "*occ-idle-test-$PID*" })
    Check 'with auto off, -Schedule removes it' ($t.Count -eq 0) "$o"
} catch {
    $script:fails++; Write-Host "  FAIL  the test stopped: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"
} finally {
    Get-ScheduledTask -TaskPath '\OCC\' -ErrorAction SilentlyContinue | Where-Object { $_.Actions[0].Arguments -like "*occ-idle-test-$PID*" } | Unregister-ScheduledTask -Confirm:$false -ErrorAction SilentlyContinue
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host $(if ($fails) { "$fails FAILED" } else { 'ALL PASSED' })
exit $fails
