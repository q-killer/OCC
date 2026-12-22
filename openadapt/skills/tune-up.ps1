<#
  tune-up.ps1 - the Tune-up: a restore point, cleanup, app and Windows updates, drivers and drive optimizing, with a
  before/after report. Each part is one step of the Tune-up playbook (journeys\34-tune-up\playbook.json), which asks
  before anything that can't be undone; this script only does the part it is given.
    tune-up.ps1 -Part snapshot        read only: free space, temp files, Recycle Bin, app updates, problem devices
    tune-up.ps1 -Part restorepoint    reuse one from the last 24 hours, else make one (needs Admin mode)
    tune-up.ps1 -Part cleanup-show    read only: what cleanup would remove, and how much
    tune-up.ps1 -Part cleanup         temp files older than 2 days, the Recycle Bin; with Admin mode also Disk Cleanup
                                      (a saved profile, cleanmgr /sagerun) and Windows' component cleanup (never /ResetBase)
    tune-up.ps1 -Part apps-list|apps  winget: list app updates; upgrade them all (accepts each app's license, as winget asks)
    tune-up.ps1 -Part windows-list|windows   Windows Update through its own API: search; download and install (Admin mode)
    tune-up.ps1 -Part drivers-list|drivers   devices with problems, and driver updates from Windows Update; installing
                                      needs Admin mode AND a restore point from the last 24 hours, or it refuses
    tune-up.ps1 -Part optimize        Optimize-Volume with no options on each fixed drive (TRIM on an SSD, defrag on a
                                      hard drive), never the drive OCC runs from (Admin mode)
    tune-up.ps1 -Part report          the before/after report: logs\assess\tune-up-<time>.md
    -Any <list-part>                  exit 0 when the list part finds something to do, 1 when there is nothing
  Exit codes: 0 ok, 1 nothing to do (with -Any), 2 failed, 3 needs Admin mode, 4 System Restore is off, 5 no restore point.
  A restart is never started: when one is needed, the report says so.
#>
param(
    [ValidateSet('snapshot', 'restorepoint', 'cleanup-show', 'cleanup', 'apps-list', 'apps', 'windows-list', 'windows',
                 'drivers-list', 'drivers', 'optimize', 'report')][string]$Part = 'snapshot',
    [switch]$Any,
    [string]$OutDir = (Join-Path $PSScriptRoot '..\logs\assess')
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
New-Item -ItemType Directory -Force $OutDir | Out-Null
$RunFile = Join-Path $OutDir 'tune-up-run.json'
$KitDrive = [IO.Path]::GetPathRoot((Resolve-Path $PSScriptRoot).Path).TrimEnd('\')

function Test-Admin { ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }
function Get-Run { if (Test-Path $RunFile) { try { return (Get-Content $RunFile -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { } }; [pscustomobject]@{ started = (Get-Date).ToString('s'); parts = [pscustomobject]@{} } }
function Set-PartResult([string]$name, [string]$status, [string]$detail, $data = $null) {
    $r = Get-Run
    $r.parts | Add-Member -NotePropertyName $name -NotePropertyValue ([pscustomobject]@{ status = $status; detail = $detail; data = $data; at = (Get-Date).ToString('s') }) -Force
    [IO.File]::WriteAllText($RunFile, ($r | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
}
function Say([string]$m) { Write-Host "  $m" }
function Stop-Part([int]$code, [string]$why) { Set-PartResult $Part $(if ($code -eq 3) { 'needs admin' } else { 'failed' }) $why; Write-Host "Result: fail $why"; exit $code }
function Need-Admin { if (-not (Test-Admin)) { Stop-Part 3 'needs Admin mode (Windows only lets an administrator do this part)' } }
function Get-FixedDrives { @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | Sort-Object DeviceID) }
function Get-FolderBytes([string]$path, [int]$olderDays = 0) {
    if (-not (Test-Path $path)) { return 0 }
    $cut = (Get-Date).AddDays(-$olderDays)
    $sum = (Get-ChildItem $path -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $olderDays -eq 0 -or $_.LastWriteTime -lt $cut } |
            Measure-Object Length -Sum).Sum
    [double]$(if ($sum) { $sum } else { 0 })
}
function Get-RecycleBytes { try { $b = 0; (New-Object -ComObject Shell.Application).NameSpace(10).Items() | ForEach-Object { $b += [double]$_.Size }; $b } catch { 0 } }
function GB([double]$b) { '{0:N1} GB' -f ($b / 1GB) }
function Get-WingetUpgrades {
    $wg = Get-Command winget -ErrorAction SilentlyContinue
    if (-not $wg) { return $null }
    $out = @(& $wg.Source upgrade --disable-interactivity --accept-source-agreements 2>$null)
    # The table: a header line with "Id" and "Version", a dashes line, then one app per line, then "N upgrades available."
    $rows = @(); $on = $false
    foreach ($l in $out) {
        if ($l -match '^-{10,}') { $on = $true; continue }
        if (-not $on) { continue }
        if ($l -match '^\d+ upgrades? available' -or -not $l.Trim()) { $on = $false; continue }
        $rows += $l.Trim()
    }
    , $rows
}
function Search-WindowsUpdate([string]$type) {
    $s = New-Object -ComObject Microsoft.Update.Session
    $r = $s.CreateUpdateSearcher().Search("IsInstalled=0 and IsHidden=0 and Type='$type'")
    , @($r.Updates)
}
function Install-WindowsUpdates($updates) {
    $s = New-Object -ComObject Microsoft.Update.Session
    $c = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach ($u in $updates) { if (-not $u.EulaAccepted) { $u.AcceptEula() }; [void]$c.Add($u) }
    $d = $s.CreateUpdateDownloader(); $d.Updates = $c; [void]$d.Download()
    $i = $s.CreateUpdateInstaller(); $i.Updates = $c
    $res = $i.Install()
    [pscustomobject]@{ code = $res.ResultCode; reboot = [bool]$res.RebootRequired; count = $c.Count }
}
function Get-RecentRestorePoint {
    $p = @(Get-ComputerRestorePoint -ErrorAction Stop | Sort-Object SequenceNumber -Descending | Select-Object -First 1)
    if (-not $p) { return $null }
    $t = [Management.ManagementDateTimeConverter]::ToDateTime($p[0].CreationTime)
    if (((Get-Date) - $t).TotalHours -lt 24) { return [pscustomobject]@{ when = $t; name = $p[0].Description } }
    $null
}

switch ($Part) {
    'snapshot' {
        if (Test-Path $RunFile) { Remove-Item $RunFile -Force }
        $drives = @(Get-FixedDrives | ForEach-Object { [ordered]@{ drive = $_.DeviceID; freeGB = [math]::Round($_.FreeSpace / 1GB, 1); sizeGB = [math]::Round($_.Size / 1GB, 1) } })
        $temp = Get-FolderBytes $env:TEMP 2
        $bin = Get-RecycleBytes
        $apps = Get-WingetUpgrades
        $bad = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.Status -in 'Error', 'Degraded', 'Unknown' } | ForEach-Object { [string]$_.FriendlyName })
        foreach ($d in $drives) { Say "$($d.drive) $($d.freeGB) GB free of $($d.sizeGB) GB" }
        Say "Temp files older than 2 days: $(GB $temp)"
        Say "Recycle Bin: $(GB $bin)"
        Say $(if ($null -eq $apps) { 'App updates: winget is not on this PC' } else { "App updates: $($apps.Count)" })
        Say "Devices with problems: $($bad.Count)$(if ($bad) { ' (' + (($bad | Select-Object -First 5) -join ', ') + ')' })"
        Say "Admin mode: $(if (Test-Admin) { 'yes' } else { 'no (restore point, Windows updates, drivers and drive optimizing need it)' })"
        Set-PartResult 'snapshot' 'ok' 'before' ([ordered]@{ drives = $drives; tempBytes = $temp; binBytes = $bin; apps = $(if ($null -eq $apps) { -1 } else { $apps.Count }); badDevices = $bad; admin = (Test-Admin) })
        Write-Host 'Result: ok'
    }
    'restorepoint' {
        Need-Admin
        try { $p = Get-RecentRestorePoint } catch { Stop-Part 4 "System Restore is off or can't be read on this PC ($($_.Exception.Message))" }
        if ($p) { Say "Using the restore point from $($p.when.ToString('g')) ($($p.name)): Windows allows one a day."; Set-PartResult 'restorepoint' 'ok' "reused $($p.when.ToString('s'))"; Write-Host 'Result: ok'; break }
        try { Checkpoint-Computer -Description 'OCC Tune-up' -RestorePointType MODIFY_SETTINGS } catch { Stop-Part 4 "Couldn't make a restore point: $($_.Exception.Message)" }
        $p = try { Get-RecentRestorePoint } catch { $null }
        if (-not $p) { Stop-Part 4 'Windows did not make the restore point (System Restore may be off for drive C:)' }
        Say "Made a restore point: $($p.name), $($p.when.ToString('g'))."
        Set-PartResult 'restorepoint' 'ok' "made $($p.when.ToString('s'))"; Write-Host 'Result: ok'
    }
    'cleanup-show' {
        $temp = Get-FolderBytes $env:TEMP 2; $bin = Get-RecycleBytes
        $sys = if (Test-Admin) { Get-FolderBytes (Join-Path $env:windir 'Temp') 2 } else { 0 }
        Say "Your temp folder (files older than 2 days): $(GB $temp)"
        Say "Recycle Bin: $(GB $bin)"
        if (Test-Admin) { Say "Windows temp folder: $(GB $sys); Disk Cleanup and Windows' component cleanup run too (their size shows after)." }
        else { Say 'Without Admin mode, only your own temp folder and Recycle Bin are cleaned.' }
        Say "Total that can be freed now: $(GB ($temp + $bin + $sys))"
        if ($Any -and ($temp + $bin + $sys) -lt 1MB) { Write-Host 'Result: ok nothing to clean'; exit 1 }
        Write-Host 'Result: ok'
    }
    'cleanup' {
        $sysDrive = Get-FixedDrives | Where-Object { $_.DeviceID -eq $env:SystemDrive } | Select-Object -First 1
        $before = [double]$sysDrive.FreeSpace
        $cut = (Get-Date).AddDays(-2); $n = 0
        foreach ($root in @($env:TEMP) + $(if (Test-Admin) { @(Join-Path $env:windir 'Temp') } else { @() })) {
            Get-ChildItem $root -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $cut } |
                ForEach-Object { try { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop; $n++ } catch { } }   # files in use stay
        }
        Say "Removed $n temp files."
        try { Clear-RecycleBin -Force -ErrorAction Stop; Say 'Emptied the Recycle Bin.' } catch { Say "Recycle Bin: $($_.Exception.Message)" }
        if (Test-Admin) {
            # Disk Cleanup with a saved profile: StateFlags0042 on the usual cleanup handlers, then cleanmgr /sagerun:42.
            $vc = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches'
            foreach ($h in 'Temporary Files', 'Thumbnail Cache', 'Delivery Optimization Files', 'Windows Error Reporting Files',
                           'Downloaded Program Files', 'Internet Cache Files', 'Update Cleanup', 'Temporary Setup Files', 'Old ChkDsk Files') {
                $k = Join-Path $vc $h
                if (Test-Path $k) { New-ItemProperty $k -Name 'StateFlags0042' -Value 2 -PropertyType DWord -Force | Out-Null }
            }
            Start-Process cleanmgr.exe -ArgumentList '/sagerun:42' -Wait -WindowStyle Hidden
            Say 'Ran Disk Cleanup with the saved profile.'
            & dism.exe /Online /Cleanup-Image /StartComponentCleanup /Quiet | Out-Null    # never /ResetBase: it makes installed updates impossible to remove
            Say "Ran Windows' component cleanup (exit $LASTEXITCODE)."
        } else { Say 'Disk Cleanup and component cleanup skipped: they need Admin mode.' }
        $after = [double](Get-FixedDrives | Where-Object { $_.DeviceID -eq $env:SystemDrive } | Select-Object -First 1).FreeSpace
        $freed = [math]::Max(0, $after - $before)
        Say "Freed $(GB $freed) on $env:SystemDrive."
        Set-PartResult 'cleanup' 'ok' "freed $(GB $freed) on $env:SystemDrive" ([ordered]@{ freedBytes = $freed; tempFiles = $n; admin = (Test-Admin) })
        Write-Host 'Result: ok'
    }
    'apps-list' {
        $apps = Get-WingetUpgrades
        if ($null -eq $apps) { Say 'winget is not on this PC, so app updates are skipped.'; Set-PartResult 'apps-list' 'skipped' 'no winget'; if ($Any) { exit 1 }; Write-Host 'Result: ok'; break }
        if (-not $apps.Count) { Say 'Every app winget knows is up to date.' } else { Say "$($apps.Count) app update(s):"; $apps | ForEach-Object { Say "  $_" } }
        Set-PartResult 'apps-list' 'ok' "$($apps.Count) update(s)" $apps
        if ($Any -and -not $apps.Count) { exit 1 }
        Write-Host 'Result: ok'
    }
    'apps' {
        $wg = Get-Command winget -ErrorAction SilentlyContinue
        if (-not $wg) { Stop-Part 2 'winget is not on this PC' }
        & $wg.Source upgrade --all --silent --disable-interactivity --accept-source-agreements --accept-package-agreements
        $code = $LASTEXITCODE
        $left = Get-WingetUpgrades
        Say "winget finished (exit $code); $(@($left).Count) update(s) still listed."
        Set-PartResult 'apps' $(if ($code -eq 0) { 'ok' } else { 'partly' }) "exit $code; $(@($left).Count) still listed"
        Write-Host $(if ($code -eq 0) { 'Result: ok' } else { "Result: ok with exit $code (some apps may need closing first)" })
    }
    'windows-list' {
        try { $u = Search-WindowsUpdate 'Software' } catch { Stop-Part 2 "Windows Update search failed: $($_.Exception.Message)" }
        if (-not $u.Count) { Say 'Windows is up to date.' } else { Say "$($u.Count) Windows update(s):"; $u | ForEach-Object { Say "  $($_.Title)" } }
        Set-PartResult 'windows-list' 'ok' "$($u.Count) update(s)" @($u | ForEach-Object { [string]$_.Title })
        if ($Any -and -not $u.Count) { exit 1 }
        Write-Host 'Result: ok'
    }
    'windows' {
        Need-Admin
        $u = Search-WindowsUpdate 'Software'
        if (-not $u.Count) { Say 'Nothing to install.'; Set-PartResult 'windows' 'ok' 'nothing to install'; Write-Host 'Result: ok'; break }
        $r = Install-WindowsUpdates $u
        Say "Installed $($r.count) update(s), result code $($r.code)$(if ($r.reboot) { '; Windows needs a restart to finish (not started: that is yours to do)' })."
        Set-PartResult 'windows' $(if ($r.code -eq 2) { 'ok' } else { 'partly' }) "$($r.count) installed, code $($r.code)$(if ($r.reboot) { ', restart needed' })" ([ordered]@{ reboot = $r.reboot })
        Write-Host 'Result: ok'
    }
    'drivers-list' {
        $bad = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.Status -in 'Error', 'Degraded', 'Unknown' })
        if ($bad) { Say "Devices with problems: $($bad.Count)"; $bad | ForEach-Object { Say "  $($_.FriendlyName) ($($_.Status), $($_.InstanceId))" } } else { Say 'No devices with problems.' }
        $u = try { Search-WindowsUpdate 'Driver' } catch { Say "Driver search failed: $($_.Exception.Message)"; @() }
        if ($u.Count) { Say "$($u.Count) driver update(s) from Windows Update:"; $u | ForEach-Object { Say "  $($_.Title)" } } else { Say 'No driver updates from Windows Update.' }
        Set-PartResult 'drivers-list' 'ok' "$($bad.Count) problem device(s), $($u.Count) driver update(s)" @($u | ForEach-Object { [string]$_.Title })
        if ($Any -and -not $u.Count) { exit 1 }
        Write-Host 'Result: ok'
    }
    'drivers' {
        Need-Admin
        $rp = try { Get-RecentRestorePoint } catch { $null }
        if (-not $rp) { Stop-Part 5 'no restore point from the last 24 hours, so drivers are not touched (run the restore point step first)' }
        $u = Search-WindowsUpdate 'Driver'
        if (-not $u.Count) { Say 'No driver updates to install.'; Set-PartResult 'drivers' 'ok' 'nothing to install'; Write-Host 'Result: ok'; break }
        $r = Install-WindowsUpdates $u
        Say "Installed $($r.count) driver update(s), result code $($r.code)$(if ($r.reboot) { '; a restart is needed (not started)' }). Restore point: $($rp.when.ToString('g'))."
        Set-PartResult 'drivers' $(if ($r.code -eq 2) { 'ok' } else { 'partly' }) "$($r.count) installed, code $($r.code)$(if ($r.reboot) { ', restart needed' })" ([ordered]@{ reboot = $r.reboot })
        Write-Host 'Result: ok'
    }
    'optimize' {
        Need-Admin
        $done = @()
        foreach ($v in @(Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.DriveType -eq 'Fixed' -and $_.DriveLetter })) {
            $dl = [string]$v.DriveLetter
            if ("${dl}:" -eq $KitDrive) { Say "${dl}: skipped (OCC runs from it)"; continue }
            try { Optimize-Volume -DriveLetter $dl -ErrorAction Stop; Say "${dl}: optimized (TRIM or defrag, as Windows chooses for the drive)"; $done += "${dl}:" }
            catch { Say "${dl}: $($_.Exception.Message)" }
        }
        Set-PartResult 'optimize' 'ok' "$($done.Count) drive(s): $($done -join ', ')"
        Write-Host 'Result: ok'
    }
    'report' {
        $r = Get-Run
        $before = if ($r.parts.snapshot) { $r.parts.snapshot.data } else { $null }
        $lines = @("# Tune-up on $env:COMPUTERNAME, $((Get-Date).ToString('yyyy-MM-dd HH:mm'))", '', '| Drive | Free before | Free after |', '|---|---|---|')
        foreach ($d in Get-FixedDrives) {
            $b = if ($before) { @($before.drives | Where-Object { $_.drive -eq $d.DeviceID }) | Select-Object -First 1 } else { $null }
            $lines += "| $($d.DeviceID) | $(if ($b) { "$($b.freeGB) GB" } else { '?' }) | $([math]::Round($d.FreeSpace / 1GB, 1)) GB |"
        }
        $lines += '', '| Part | Result |', '|---|---|'
        $restart = $false
        foreach ($p in $r.parts.PSObject.Properties) {
            if ($p.Name -eq 'snapshot') { continue }
            $lines += "| $($p.Name) | $($p.Value.status): $($p.Value.detail) |"
            if ($p.Value.data -and $p.Value.data.reboot) { $restart = $true }
        }
        if ($restart) { $lines += '', 'Windows needs a restart to finish the updates. It was not started.' }
        $file = Join-Path $OutDir ("tune-up-$env:COMPUTERNAME-$((Get-Date).ToString('yyyyMMdd-HHmm')).md")
        [IO.File]::WriteAllLines($file, $lines, (New-Object Text.UTF8Encoding($false)))
        $sys = Get-FixedDrives | Where-Object { $_.DeviceID -eq $env:SystemDrive } | Select-Object -First 1
        $b = if ($before) { @($before.drives | Where-Object { $_.drive -eq $env:SystemDrive }) | Select-Object -First 1 } else { $null }
        $done = @($r.parts.PSObject.Properties | Where-Object { $_.Name -ne 'snapshot' -and $_.Value.status -eq 'ok' }).Count
        $skip = @($r.parts.PSObject.Properties | Where-Object { $_.Value.status -in 'needs admin', 'failed', 'skipped' } | ForEach-Object { "$($_.Name) ($($_.Value.status))" })
        Write-Host ''
        Write-Host 'Tune-up summary'
        Write-Host ("Tune-up finished: $done part(s) done" + $(if ($b) { ", $env:SystemDrive free space $($b.freeGB) GB -> $([math]::Round($sys.FreeSpace / 1GB, 1)) GB" } else { '' }) +
                    $(if ($skip) { "; not done: $($skip -join ', ')" } else { '' }) + $(if ($restart) { '; a restart is needed to finish (not started)' } else { '' }) + ". Report: $file")
        Write-Host 'Result: ok'
    }
}
exit 0
