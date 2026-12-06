<#
  assess.ps1 - quick, read-only health and setup check of THIS PC, with findings you can act on.
  1. Collects facts (hardware, disks, memory, network, security, updates, errors, startup apps). No admin needed;
     anything that needs admin or isn't available is skipped and listed.
  2. Fixed rules flag the clear problems (low disk, failing drive, antivirus off, pending reboot, ...). These are code.
  3. The local model adds observations, and every one must name the facts it rests on; any that don't are dropped.
  Nothing leaves this PC. Saves logs\assess\assess-<pc>-<time>.html and .json.

    .\assess.ps1
    .\assess.ps1 -Focus 'slow when opening Outlook'
#>
param(
    [string]$Focus = '',
    [string]$OutDir = (Join-Path $PSScriptRoot '..\logs\assess'),
    [switch]$NoModel,
    [string]$FactsFile            # testing: load facts from JSON instead of collecting
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\llm.ps1')
New-Item -ItemType Directory -Force $OutDir | Out-Null
$OutDir = (Resolve-Path $OutDir).Path

$facts = [ordered]@{}
$skipped = [Collections.Generic.List[string]]::new()
function Add-Facts([string]$group, [scriptblock]$collect) {
    try {
        $r = & $collect
        if ($r -is [System.Collections.IDictionary]) { foreach ($k in $r.Keys) { if ($null -ne $r[$k] -and "$($r[$k])" -ne '') { $facts["$group.$k"] = $r[$k] } } }
    } catch { $skipped.Add("$group ($($_.Exception.Message.Split([Environment]::NewLine)[0]))") }
}
$GB = { param($b) [math]::Round([double]$b / 1GB, 1) }

if ($FactsFile) {
    (Get-Content $FactsFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $facts[$_.Name] = $_.Value }
} else {
    Write-Host 'Collecting facts (read-only)...' -ForegroundColor DarkGray
    Add-Facts 'os' {
        $o = Get-CimInstance Win32_OperatingSystem
        [ordered]@{ name = $o.Caption; version = $o.Version; build = $o.BuildNumber; arch = $o.OSArchitecture
                    installed = $o.InstallDate.ToString('yyyy-MM-dd'); uptimeDays = [math]::Round(((Get-Date) - $o.LastBootUpTime).TotalDays, 1)
                    ramFreeGB = [math]::Round($o.FreePhysicalMemory / 1MB, 1); ramTotalGB = [math]::Round($o.TotalVisibleMemorySize / 1MB, 1)
                    ramUsedPct = [math]::Round(100 * (1 - $o.FreePhysicalMemory / $o.TotalVisibleMemorySize)) }
    }
    Add-Facts 'pc' {
        $c = Get-CimInstance Win32_ComputerSystem; $b = Get-CimInstance Win32_BIOS; $bb = Get-CimInstance Win32_BaseBoard
        [ordered]@{ maker = $c.Manufacturer; model = $c.Model; board = "$($bb.Manufacturer) $($bb.Product)"; serial = $b.SerialNumber
                    bios = "$($b.SMBIOSBIOSVersion) ($($b.ReleaseDate.ToString('yyyy-MM-dd')))"; domainJoined = [bool]$c.PartOfDomain }
    }
    Add-Facts 'cpu' {
        $p = Get-CimInstance Win32_Processor | Select-Object -First 1
        [ordered]@{ name = $p.Name.Trim(); cores = $p.NumberOfCores; threads = $p.NumberOfLogicalProcessors; maxMHz = $p.MaxClockSpeed
                    loadPct = $p.LoadPercentage }
    }
    Add-Facts 'ram' {
        $m = @(Get-CimInstance Win32_PhysicalMemory)
        [ordered]@{ sticks = $m.Count; perStickGB = (($m | ForEach-Object { & $GB $_.Capacity }) -join ', ')
                    ratedMHz = (($m.Speed | Sort-Object -Unique) -join ', '); runningMHz = (($m.ConfiguredClockSpeed | Sort-Object -Unique) -join ', ')
                    parts = (($m.PartNumber | ForEach-Object { "$_".Trim() } | Sort-Object -Unique) -join ', ') }
    }
    Add-Facts 'gpu' {
        $ErrorActionPreference = 'Continue'
        $v = @(Get-CimInstance Win32_VideoController)
        $h = [ordered]@{ names = ($v.Name -join '; '); drivers = (($v | ForEach-Object { "$($_.DriverVersion) ($($_.DriverDate.ToString('yyyy-MM-dd')))" }) -join '; ') }
        if (Get-Command nvidia-smi -ErrorAction SilentlyContinue) {
            $n = & nvidia-smi --query-gpu=name,memory.total,memory.used,temperature.gpu,pcie.link.gen.max,pcie.link.width.current,pcie.link.width.max --format=csv,noheader,nounits 2>$null | Select-Object -First 1
            if ($n) { $x = $n -split ',\s*'; $h.nvidia = $x[0]; $h.vramGB = [math]::Round([double]$x[1] / 1024); $h.vramUsedGB = [math]::Round([double]$x[2] / 1024, 1)
                      $h.tempC = $x[3]; $h.pcie = "Gen$($x[4]) x$($x[5])"; $h.pcieMaxWidth = "x$($x[6])" }
        }
        $h
    }
    Add-Facts 'disk' {
        $h = [ordered]@{}; $i = 0
        foreach ($d in Get-PhysicalDisk) {
            $h["$i"] = "$($d.FriendlyName) | $($d.MediaType) | $($d.BusType) | $(& $GB $d.Size) GB | health $($d.HealthStatus) | $($d.OperationalStatus)"; $i++
        }
        $h
    }
    Add-Facts 'volume' {
        $h = [ordered]@{}
        foreach ($v in Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3') {
            $h[$v.DeviceID.TrimEnd(':')] = "$($v.FileSystem) | $(& $GB $v.Size) GB | $(& $GB $v.FreeSpace) GB free ($([math]::Round(100 * $v.FreeSpace / [math]::Max(1, $v.Size)))%)"
        }
        $h
    }
    Add-Facts 'net' {
        $ErrorActionPreference = 'Continue'
        $h = [ordered]@{}; $i = 0
        foreach ($c in Get-NetIPConfiguration | Where-Object { $_.NetAdapter.Status -eq 'Up' }) {
            $dhcp = (Get-NetIPInterface -InterfaceIndex $c.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).Dhcp
            $h["$i"] = "$($c.InterfaceAlias) | $($c.NetAdapter.LinkSpeed) | IP $($c.IPv4Address.IPAddress -join ',') | gw $($c.IPv4DefaultGateway.NextHop -join ',') | DNS $($c.DNSServer.ServerAddresses -join ',') | DHCP $dhcp"; $i++
        }
        $w = (netsh wlan show interfaces) 2>$null | Out-String
        if ($w -match 'SSID\s+:\s+(.+)') { $h.wifiSsid = $Matches[1].Trim() }
        if ($w -match 'Signal\s+:\s+(\d+)%') { $h.wifiSignalPct = [int]$Matches[1] }
        $h
    }
    Add-Facts 'security' {
        $h = [ordered]@{}
        try { $m = Get-MpComputerStatus; $h.defenderRealtime = $m.RealTimeProtectionEnabled; $h.defenderSigAgeDays = $m.AntivirusSignatureAge } catch { $h.defender = 'unavailable' }
        try { $h.firewallOff = ((Get-NetFirewallProfile | Where-Object { -not $_.Enabled }).Name -join ',') ; if (-not $h.firewallOff) { $h.firewallOff = 'none' } } catch { }
        $lua = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -ErrorAction SilentlyContinue).EnableLUA
        if ($null -ne $lua) { $h.uacOn = [bool]$lua }
        $h.otherAntivirus = ((Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction SilentlyContinue).displayName -join ', ')
        $h
    }
    Add-Facts 'updates' {
        $last = Get-HotFix | Where-Object InstalledOn | Sort-Object InstalledOn -Descending | Select-Object -First 1
        $pending = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -or
                   (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
        [ordered]@{ lastHotfix = "$($last.HotFixID) $($last.InstalledOn.ToString('yyyy-MM-dd'))"; daysSinceLast = [int]((Get-Date) - $last.InstalledOn).TotalDays
                    rebootPending = $pending }
    }
    Add-Facts 'events7d' {
        $e = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Level = 1, 2; StartTime = (Get-Date).AddDays(-7) } -MaxEvents 2000 -ErrorAction SilentlyContinue)
        [ordered]@{ systemErrors = $e.Count
                    topSources = (($e | Group-Object ProviderName | Sort-Object Count -Descending | Select-Object -First 5 | ForEach-Object { "$($_.Name) x$($_.Count)" }) -join '; ')
                    unexpectedShutdowns = @($e | Where-Object { $_.Id -eq 41 -and $_.ProviderName -match 'Kernel-Power' }).Count
                    diskErrors = @($e | Where-Object { $_.ProviderName -match '^(disk|Ntfs|stornvme|storahci)$' }).Count }
    }
    Add-Facts 'startup' {
        $s = @(Get-CimInstance Win32_StartupCommand)
        [ordered]@{ count = $s.Count; items = (($s.Name | Sort-Object -Unique | Select-Object -First 25) -join '; ') }
    }
    Add-Facts 'topMemory' {
        $h = [ordered]@{}
        Get-Process | Group-Object ProcessName | ForEach-Object { [pscustomobject]@{ n = $_.Name; mb = [math]::Round(($_.Group | Measure-Object WorkingSet64 -Sum).Sum / 1MB) } } |
            Sort-Object mb -Descending | Select-Object -First 8 | ForEach-Object { $h[$_.n] = "$($_.mb) MB" }
        $h
    }
    Add-Facts 'software' {
        $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
                'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
        $apps = @(Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -and -not $_.SystemComponent } |
                  ForEach-Object { $_.DisplayName.Trim() } | Sort-Object -Unique)
        [ordered]@{ count = $apps.Count; names = (($apps | Select-Object -First 90) -join '; ') }
    }
    Add-Facts 'battery' {
        $b = Get-CimInstance Win32_Battery | Select-Object -First 1
        if ($b) { [ordered]@{ chargePct = $b.EstimatedChargeRemaining; status = $b.BatteryStatus } } else { [ordered]@{} }
    }
}

# ---- fixed rules: clear problems, decided in code -------------------------------------------
$rules = [Collections.Generic.List[object]]::new()
function Rule($sev, $title, $keys, $action) { $rules.Add([pscustomobject]@{ severity = $sev; title = $title; facts = @($keys); action = $action; by = 'rule' }) }
function F($k) { if ($facts.Contains($k)) { $facts[$k] } else { $null } }

foreach ($k in @($facts.Keys | Where-Object { $_ -like 'volume.*' })) {
    if ($facts[$k] -match '\((\d+)%\)' -and [int]$Matches[1] -lt 10) { Rule 'high' "Drive $($k.Split('.')[1]): is almost full ($($Matches[1])% free)" $k 'Free space: clear temp files and Downloads, move big files, or add storage. Under ~10% free, Windows updates and performance suffer.' }
    elseif ($facts[$k] -match '\((\d+)%\)' -and [int]$Matches[1] -lt 20) { Rule 'medium' "Drive $($k.Split('.')[1]): is getting full ($($Matches[1])% free)" $k 'Plan a cleanup before it drops under 10%.' }
}
foreach ($k in @($facts.Keys | Where-Object { $_ -like 'disk.*' })) {
    if ($facts[$k] -match 'health (\w+)' -and $Matches[1] -ne 'Healthy') { Rule 'high' "A drive reports health '$($Matches[1])'" $k 'Back up this drive now, then check it with the maker''s tool and plan a replacement.' }
}
if ((F 'events7d.diskErrors') -gt 0) { Rule 'high' "$(F 'events7d.diskErrors') disk/file-system errors in the last 7 days" 'events7d.diskErrors' 'Back up first, then check the drive (chkdsk, maker''s SMART tool) and cables.' }
if ((F 'events7d.unexpectedShutdowns') -gt 0) { Rule 'medium' "$(F 'events7d.unexpectedShutdowns') unexpected shutdown(s) in the last 7 days" 'events7d.unexpectedShutdowns' 'Ask whether these were power cuts or held power buttons; if not, check the power supply, temperatures and drivers.' }
if ((F 'security.defenderRealtime') -eq $false -and -not (F 'security.otherAntivirus')) { Rule 'high' 'Real-time antivirus protection is off' 'security.defenderRealtime' 'Turn on Defender real-time protection, or confirm another antivirus is installed and active.' }
if ((F 'security.defenderSigAgeDays') -gt 7) { Rule 'medium' "Antivirus definitions are $(F 'security.defenderSigAgeDays') days old" 'security.defenderSigAgeDays' 'Run Windows Update or update Defender definitions.' }
if ((F 'security.firewallOff') -and (F 'security.firewallOff') -ne 'none') { Rule 'high' "Firewall is off for: $(F 'security.firewallOff')" 'security.firewallOff' 'Turn the Windows firewall back on for those profiles unless another firewall manages this PC.' }
if ((F 'security.uacOn') -eq $false) { Rule 'high' 'User Account Control is turned off' 'security.uacOn' 'Turn UAC back on; with it off, every program runs with full rights.' }
if ((F 'updates.rebootPending') -eq $true) { Rule 'medium' 'A restart is pending to finish updates' 'updates.rebootPending' 'Restart when convenient so updates finish installing.' }
if ((F 'updates.daysSinceLast') -gt 45) { Rule 'medium' "No Windows update installed in $(F 'updates.daysSinceLast') days" 'updates.daysSinceLast' 'Check Windows Update for failed or paused updates.' }
if ((F 'os.uptimeDays') -gt 30) { Rule 'low' "Not restarted in $(F 'os.uptimeDays') days" 'os.uptimeDays' 'A restart often clears slowdowns and finishes updates.' }
if ((F 'os.ramUsedPct') -gt 85) { Rule 'medium' "Memory is $(F 'os.ramUsedPct')% used right now" 'os.ramUsedPct', 'topMemory.*' 'See the top memory users below; close or replace the heaviest, or add RAM if this is normal.' }
if ((F 'startup.count') -gt 15) { Rule 'low' "$(F 'startup.count') programs start with Windows" 'startup.count' 'Disable the ones not needed at login (Task Manager > Startup) to speed up boot.' }
if ((F 'net.wifiSignalPct') -and (F 'net.wifiSignalPct') -lt 50) { Rule 'medium' "Weak Wi-Fi signal ($(F 'net.wifiSignalPct')%)" 'net.wifiSignalPct' 'Move closer to the access point, check for interference, or use a wired connection or extender.' }
if ((F 'ram.ratedMHz') -and (F 'ram.runningMHz') -and [int]("$(F 'ram.runningMHz')".Split(',')[0]) -lt [int]("$(F 'ram.ratedMHz')".Split(',')[0])) {
    Rule 'info' "RAM runs at $(F 'ram.runningMHz') MHz; the sticks are rated $(F 'ram.ratedMHz')" 'ram.runningMHz', 'ram.ratedMHz', 'cpu.name' 'Often the processor''s own limit (then nothing to fix). On gaming boards, XMP/EXPO in the BIOS may raise it.'
}

# Expert checks the capability bench showed models miss (Nov 2026): now rules, so they're never missed.
$dns = @($facts.Keys | Where-Object { $_ -like 'net.*' } | ForEach-Object { if ("$($facts[$_])" -match 'DNS ([\d.,]+)') { $Matches[1] -split ',' } })
$public = @($dns | Where-Object { $_ -match '^(8\.8\.[48]\.[48]|1\.[01]\.[01]\.1|9\.9\.9\.9|208\.67\.22[02]\.22[02]|4\.2\.2\.\d)$' })
if ((F 'pc.domainJoined') -eq $true -and $public) {
    Rule 'high' "Domain-joined PC uses public DNS ($($public -join ', '))" 'pc.domainJoined', 'net.*' 'Point DNS at the domain controllers; public DNS can''t resolve the domain, which breaks logons, Group Policy and file shares.'
}
$av = @("$(F 'security.otherAntivirus')" -split ',\s*' | Where-Object { $_ -and $_ -notmatch 'Windows Defender|Microsoft Defender' })
if ($av.Count -ge 1 -and (F 'security.defenderRealtime') -eq $true) {
    Rule 'medium' "Two antivirus products active ($($av -join ', ') plus Defender)" 'security.otherAntivirus', 'security.defenderRealtime' 'Keep one: uninstall the other, or let Defender drop to passive mode. Two real-time scanners slow the PC and can conflict.'
}
if ((F 'gpu.pcie') -match 'x(\d+)' -and (F 'gpu.pcieMaxWidth') -match 'x(\d+)') {
    $cur = [int](("$(F 'gpu.pcie')") -replace '.*x', ''); $mx = [int](("$(F 'gpu.pcieMaxWidth')") -replace '.*x', '')
    if ($cur -lt $mx) { Rule 'medium' "Graphics card runs at x$cur of its x$mx lanes" 'gpu.pcie', 'gpu.pcieMaxWidth' 'Check it''s in the main x16 slot and fully seated; a narrow link slows anything that moves data to the card.' }
}
$sizes = @("$(F 'ram.perStickGB')" -split ',\s*' | Where-Object { $_ } | Sort-Object -Unique)
if ($sizes.Count -gt 1) { Rule 'low' "Mismatched RAM sticks ($(F 'ram.perStickGB') GB)" 'ram.perStickGB' 'Mixed sizes run only partly in dual channel. Matching pairs give full memory bandwidth.' }
if ("$(F 'os.name')" -match 'Windows 10') { Rule 'high' 'Windows 10 is out of support (ended Oct 14, 2025)' 'os.name' 'Upgrade to Windows 11 if the hardware qualifies, or enrol in Extended Security Updates; otherwise it gets no security fixes.' }

# ---- model observations: must cite facts -----------------------------------------------------
$observations = @(); $modelUsed = ''
if (-not $NoModel) {
    $schema = @{
        type = 'object'; required = @('summary', 'findings')
        properties = @{
            summary  = @{ type = 'string' }
            findings = @{ type = 'array'; items = @{
                type = 'object'; required = @('severity', 'title', 'facts', 'detail', 'action')
                properties = @{ severity = @{ type = 'string'; enum = @('info', 'low', 'medium', 'high') }
                                title = @{ type = 'string' }; facts = @{ type = 'array'; items = @{ type = 'string' } }
                                detail = @{ type = 'string' }; action = @{ type = 'string' } } } }
        }
    }
    $system = @"
You are an experienced field engineer reviewing one PC. Use ONLY the facts given (key: value). Do not invent facts.
Write up to 8 findings that a technician would act on or tell the owner: problems, risks, likely causes of the user's concern,
and useful upgrade or setup observations. Each finding MUST list the exact fact keys it relies on in 'facts'.
If a fact only suggests something, say what to check rather than stating it as true. Skip anything the rules already list.
Keep each detail to 1-2 sentences and each action to one concrete step. 'summary' = 2-3 sentences: what this PC is, its overall state.
"@
    $user = "User's concern: $(if ($Focus) { $Focus } else { '(none - general check)' })`n`nRules already found:`n" +
            (($rules | ForEach-Object { "- $($_.title)" }) -join "`n") + "`n`nFacts:`n" +
            (($facts.Keys | ForEach-Object { "$_`: $($facts[$_])" }) -join "`n")
    try {
        Write-Host 'Asking the local model for observations...' -ForegroundColor DarkGray
        $r = Invoke-LLM -System $system -User $user -Schema $schema -Model (Select-Model -Role writer -Url $env:FK_OLLAMA -Backend $(if ($env:FK_BACKEND) { $env:FK_BACKEND } else { 'ollama' })) `
                        -MaxTokens 2000 -Ctx 16384 -TimeoutSec 300
        $modelUsed = $r.Model
        $summary = $r.Data.summary
        $observations = @(foreach ($f in @($r.Data.findings)) {
            # A finding counts only if every fact it cites exists (wildcards like topMemory.* match a group).
            $cited = @($f.facts | Where-Object { $_ })
            $real = @($cited | Where-Object { $c = $_; $facts.Contains($c) -or ($c.EndsWith('*') -and @($facts.Keys | Where-Object { $_ -like $c }).Count) -or @($facts.Keys | Where-Object { $_ -like "$c.*" }).Count })
            if ($cited.Count -and $real.Count -eq $cited.Count) { $f | Add-Member -NotePropertyName by -NotePropertyValue 'model' -PassThru }
            else { Write-Host "  (dropped an observation that cited missing facts: $($f.title))" -ForegroundColor DarkGray }
        })
    } catch { Write-Warning "Model observations skipped: $($_.Exception.Message)" }
}

# ---- report ------------------------------------------------------------------------------------
$order = @{ high = 0; medium = 1; low = 2; info = 3 }
$all = @(@($rules) + @($observations) | Sort-Object { $order[[string]$_.severity] })
$pcName = if ($env:COMPUTERNAME) { $env:COMPUTERNAME } else { 'pc' }
$stamp = Get-Date -Format 'yyyyMMdd-HHmm'
$base = Join-Path $OutDir "assess-$pcName-$stamp"
[ordered]@{ pc = $pcName; time = (Get-Date).ToString('o'); focus = $Focus; model = $modelUsed; summary = $summary
            findings = $all; facts = $facts; skipped = $skipped } | ConvertTo-Json -Depth 6 | Set-Content -Encoding UTF8 "$base.json"

$enc = { param($s) [System.Net.WebUtility]::HtmlEncode([string]$s) }
$sevColor = @{ high = '#ff3b6b'; medium = '#ffb020'; low = '#00e5ff'; info = '#8a96a8' }
$rows = ($all | ForEach-Object {
    "<tr><td style='color:$($sevColor[[string]$_.severity])'><b>$($_.severity.ToUpper())</b></td><td><b>$(& $enc $_.title)</b><br>$(& $enc $_.detail)" +
    "<div class=act>&rarr; $(& $enc $_.action)</div><div class=src>$($_.by): $(& $enc ($_.facts -join ', '))</div></td></tr>" }) -join "`n"
$factRows = ($facts.Keys | ForEach-Object { "<tr><td>$(& $enc $_)</td><td>$(& $enc $facts[$_])</td></tr>" }) -join "`n"
@"
<!doctype html><html><head><meta charset=utf-8><title>Assessment $pcName</title><style>
body{background:#0b0f17;color:#d8e1ee;font:14px/1.45 Consolas,'Share Tech Mono',monospace;margin:24px;max-width:1100px}
h1,h2{color:#00e5ff;font-weight:normal;letter-spacing:1px} h1 span{color:#ff2bd6}
table{border-collapse:collapse;width:100%;margin-bottom:24px} td{border-bottom:1px solid #1d2636;padding:6px 8px;vertical-align:top}
.act{color:#7cffb2;margin-top:4px}.src{color:#5d6b80;font-size:12px}.sum{border-left:3px solid #ff2bd6;padding:8px 12px;background:#111827}
</style></head><body>
<h1>PC ASSESSMENT <span>// $(& $enc $pcName)</span></h1>
<p>$(Get-Date -Format 'yyyy-MM-dd HH:mm') &middot; read-only &middot; nothing left this PC$(if ($Focus) { " &middot; concern: $(& $enc $Focus)" })$(if ($modelUsed) { " &middot; observations by $(& $enc $modelUsed)" })</p>
$(if ($summary) { "<div class=sum>$(& $enc $summary)</div>" })
<h2>Findings</h2><table>$rows</table>
<h2>Facts collected</h2><table>$factRows</table>
$(if ($skipped.Count) { "<p class=src>Skipped: $(& $enc ($skipped -join '; '))</p>" })
</body></html>
"@ | Set-Content -Encoding UTF8 "$base.html"

# ---- console -------------------------------------------------------------------------------------
Write-Host ''
if ($summary) { Write-Host $summary -ForegroundColor Cyan; Write-Host '' }
if (-not $all.Count) { Write-Host 'No problems found.' -ForegroundColor Green }
foreach ($f in $all) {
    $c = @{ high = 'Red'; medium = 'Yellow'; low = 'Cyan'; info = 'Gray' }[[string]$f.severity]
    Write-Host ("[{0}] {1}" -f $f.severity.ToUpper(), $f.title) -ForegroundColor $c
    if ($f.detail) { Write-Host "    $($f.detail)" }
    Write-Host "    -> $($f.action)" -ForegroundColor DarkGreen
}
Write-Host "`nFacts: $($facts.Count) collected$(if ($skipped.Count) { ", $($skipped.Count) group(s) skipped" })."
Write-Host "Saved: $base.html"
