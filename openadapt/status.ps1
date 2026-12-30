<#
  status.ps1 - how OCC is doing, and Windows restarts. Shared by the tray icon (tools\occ-tray.ps1) and the agent.
    . openadapt\status.ps1; Get-OccStatus            the page, the model engine, the agent, a pending restart
    powershell -File openadapt\status.ps1 -Json      the same as one line of JSON (no admin; reads only)
  Why: Windows restarts for updates on its own, and after a restart nothing of OCC runs until someone signs in (it runs
  as the user, with no service). A forced password change at the sign-in screen is the person's to do. So OCC says
  when a restart is coming, says when it is back after one, and marks work a restart cut short as "interrupted".
  Pending restart: the keys Windows Update and Windows servicing set when they need one (readable without admin):
    HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired
    HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending
    HKLM\SYSTEM\CurrentControlSet\Control\Session Manager  PendingFileRenameOperations (files replaced at restart)
#>
param([switch]$Json)

$script:StKit = Split-Path $PSScriptRoot -Parent
$script:StLogs = Join-Path $PSScriptRoot 'logs'
if (-not (Get-Command Get-SmartAppControl -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'platform.ps1') }

function Get-RestartPending {
    # -> $null when none, else the reason in words
    if ($env:OS -ne 'Windows_NT') { return $null }
    $why = @()
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $why += 'Windows Update' }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $why += 'Windows servicing' }
    $ren = try { (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction Stop).PendingFileRenameOperations } catch { $null }
    if ($ren) { $why += 'files to replace at restart' }
    if ($why) { $why -join ', ' } else { $null }
}

function Get-LastBoot {
    try { (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime } catch { $null }
}

# Runs a restart cut short: no result (state.json), and their last heartbeat is older than this boot. Each gets a
# state.json "interrupted" and a closing line in its log, so the page shows INTERRUPTED with "Run it again".
function Set-InterruptedRuns($Boot = (Get-LastBoot), [string]$AgentDir = (Join-Path $script:StLogs 'agent')) {   # untyped: no boot time = nothing to do
    $agent = $AgentDir
    if (-not $Boot -or -not (Test-Path $agent)) { return @() }
    $out = @()
    foreach ($d in Get-ChildItem $agent -Directory -ErrorAction SilentlyContinue) {
        if (Test-Path (Join-Path $d.FullName 'state.json')) { continue }
        $hb = Join-Path $d.FullName 'heartbeat'; $ev = Join-Path $d.FullName 'events.jsonl'
        $last = if (Test-Path $hb) { (Get-Item $hb).LastWriteTime } elseif (Test-Path $ev) { (Get-Item $ev).LastWriteTime } else { continue }
        if ($last -ge $Boot) { continue }                         # still running, or ended after this boot: not ours
        if (($Boot - $last).TotalHours -gt 2) { continue }      # stopped long before the restart: a crash, not this
        $req = Join-Path $d.FullName 'request.txt'
        $task = if (Test-Path $req) { (Get-Content $req -Raw -Encoding UTF8).Trim() } else { $d.Name }
        $text = "Interrupted: Windows restarted ($($Boot.ToString('yyyy-MM-dd HH:mm'))) while this was running. Nothing after $($last.ToString('HH:mm')) was done; run it again to finish."
        $state = [ordered]@{ outcome = 'interrupted'; answer = $text; task = $task; steps = @(); time = (Get-Date).ToString('s') }
        [IO.File]::WriteAllText((Join-Path $d.FullName 'state.json'), ($state | ConvertTo-Json -Depth 3), (New-Object Text.UTF8Encoding($false)))
        $n = if (Test-Path $ev) { @(Get-Content $ev -Encoding UTF8).Count } else { 0 }
        foreach ($k in 'interrupted', 'end') {
            $n++; $line = [ordered]@{ n = $n; t = (Get-Date).ToString('s'); kind = $k; text = $text }
            if ($k -eq 'end') { $line.outcome = 'interrupted' }
            Add-Content $ev ($line | ConvertTo-Json -Compress) -Encoding UTF8
        }
        $out += [pscustomobject]@{ Id = $d.Name; Task = $task }
    }
    $out
}

function Get-OccStatus {
    $procs = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe' OR Name='python.exe'" -ErrorAction SilentlyContinue)
    $page = $procs | Where-Object { $_.CommandLine -match 'frontdoor\.ps1' } | Select-Object -First 1
    $agents = @($procs | Where-Object { $_.CommandLine -match 'occ_agent\.py' })
    $ollama = try { $null = Invoke-RestMethod 'http://127.0.0.1:11434/api/tags' -TimeoutSec 2; $true } catch { $false }
    $running = @()
    foreach ($a in $agents) {
        if ($a.CommandLine -match '--run-dir\s+"?([^"]+?)"?(\s+--|\s*$)') {
            $dir = $Matches[1]; $req = Join-Path $dir 'request.txt'
            $running += [pscustomobject]@{ Dir = $dir; Task = $(if (Test-Path $req) { (Get-Content $req -Raw -Encoding UTF8).Trim() } else { Split-Path $dir -Leaf }) }
        }
    }
    [pscustomobject]@{
        Page          = [bool]$page
        PagePid       = $(if ($page) { $page.ProcessId } else { $null })
        Ollama        = $ollama
        AgentRuns     = $running
        RestartReason = Get-RestartPending
        LastBoot      = Get-LastBoot
        Version       = $(try { (Get-Content (Join-Path $script:StKit 'VERSION') -TotalCount 1).Trim() } catch { '?' })
        SmartAppControl = $(try { Get-SmartAppControl } catch { [pscustomobject]@{ State = 'unknown'; Enforcing = $false; Message = '' } })
    }
}

if ($Json) {
    $s = Get-OccStatus
    [ordered]@{ page = $s.Page; ollama = $s.Ollama; agent_runs = @($s.AgentRuns | ForEach-Object { $_.Task }); restart_pending = $s.RestartReason
                last_boot = $(if ($s.LastBoot) { $s.LastBoot.ToString('s') }); version = $s.Version
                smart_app_control = $s.SmartAppControl.State } | ConvertTo-Json -Compress
}
