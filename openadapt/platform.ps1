# platform.ps1 - the only place that knows which system the kit is on. Everything else asks here.
# Works in Windows PowerShell 5.1 and PowerShell 7 (Windows, macOS, Linux). No admin/root anywhere.
#   Get-KitPlatform        os, arch, key (windows-x64 | macos-arm64 | macos-x64 | linux-x64 | linux-arm64)
#   Get-KitBinDir          <kit>\bin\<key>   (per-system programs; models and scripts are shared)
#   Get-SmartAppControl    Windows 11 Smart App Control state (off | on | evaluation | unknown | n/a), read-only
#   Find-KitExe name       the kit's copy first, then the system's
#   Get-KitPython          the kit's Python (agent, notices, add-ons)
#   Get-VramGB / Get-RamGB graphics memory and RAM, cached (OCC_VRAM_GB sets the first by hand)
#   Get-GpuSummary         the graphics in one plain line, and whether models run on it or on the processor
#   Move-KitModels from to Ollama models already in another kit folder: moved on the same drive, copied from another
#   Get-SharedDrives       drives a Citrix or remote session can also see (mapped network drives); Get-InsidePath
#   Open-KitUrl url        default browser
#   Register-KitSchedule / Unregister-KitSchedule / Get-KitSchedules   Task Scheduler | launchd | crontab (all per-user)
#   Unblock-KitFiles dir   remove download marks / ad-hoc sign / set execute bits

$script:KitRoot = Split-Path $PSScriptRoot -Parent          # the folder that holds openadapt\, bin\, models\, tools\
$script:OaRoot  = $PSScriptRoot

function Get-KitPlatform {
    if ($script:FkPlat) { return $script:FkPlat }
    $win = ($PSVersionTable.PSEdition -eq 'Desktop') -or $IsWindows
    $os = if ($win) { 'windows' } elseif ($IsMacOS) { 'macos' } else { 'linux' }
    $arch = 'x64'
    try {
        $a = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
        if ($a -match 'Arm64') { $arch = 'arm64' }
    } catch { if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { $arch = 'arm64' } }
    $script:FkPlat = [pscustomobject]@{ OS = $os; Arch = $arch; Key = "$os-$arch"; IsWindows = $win
                                        Exe = $(if ($win) { '.exe' } else { '' }) }
    $script:FkPlat
}

function Get-KitBinDir { Join-Path (Join-Path $script:KitRoot 'bin') (Get-KitPlatform).Key }

# Smart App Control: Windows 11's app-control gate for consumers. When it is fully on (enforcement), it blocks unknown
# unsigned programs and runs unsigned scripts in Constrained Language Mode, which stops most of the kit. We only read
# the setting (HKLM\...\CI\Policy\VerifiedAndReputablePolicyState: 0 off, 1 on/enforcement, 2 evaluation = blocks
# nothing). We never change it: turning it off needs an administrator and a Windows reset to turn back on, so that is
# the person's own choice in Windows Security. Returns @{ State; Enforcing; Message } or State 'n/a' off Windows.
function Get-SmartAppControl {
    if (-not (Get-KitPlatform).IsWindows) { return [pscustomobject]@{ State = 'n/a'; Enforcing = $false; Message = '' } }
    $v = try { (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -ErrorAction Stop).VerifiedAndReputablePolicyState } catch { $null }
    $state = switch ($v) { 0 { 'off' } 1 { 'on' } 2 { 'evaluation' } default { 'unknown' } }
    $msg = if ($state -eq 'on') {
        'Smart App Control is on (enforcement) on this PC. This copy of Open Cruise Control is not signed, so Windows ' +
        'will block its scripts and screen control. To use it here, either turn Smart App Control off in Windows ' +
        'Security > App & browser control (that needs an administrator, and a Windows reset to turn back on), or ' +
        'run a signed build of the kit.'
    } else { '' }
    [pscustomobject]@{ State = $state; Enforcing = ($state -eq 'on'); Message = $msg }
}

function Find-KitExe([string]$Name) {
    $p = Get-KitPlatform
    $bin = Get-KitBinDir
    if (Test-Path $bin) {
        $hit = Get-ChildItem $bin -Recurse -Depth 4 -File -Filter "$Name$($p.Exe)" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    $sys = Get-Command "$Name$($p.Exe)" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($sys) { return $sys.Source }
    $null
}

function Get-KitPython {
    $p = Get-KitPlatform
    if ($p.IsWindows) {
        $w = Join-Path $script:OaRoot 'python\python.exe'           # embeddable build from setup-openadapt.ps1
        if (Test-Path $w) { return $w }
    }
    # setup-platform.ps1 -OpenAdapt: bin/<system>/python/<version>/python/bin/python3 (newest version wins)
    $py = Join-Path (Get-KitBinDir) 'python'
    if (Test-Path $py) {
        $hit = Get-ChildItem $py -Recurse -Depth 4 -File -Filter 'python3' -ErrorAction SilentlyContinue |
               Where-Object { (Split-Path $_.DirectoryName -Leaf) -eq 'bin' } | Sort-Object FullName -Descending | Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    $null
}

# ---- hardware ---------------------------------------------------------------------------
function Get-RamGB {
    if ($script:FkRam) { return $script:FkRam }
    $p = Get-KitPlatform; $gb = 8
    try {
        if ($p.IsWindows) { $gb = (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB }
        elseif ($p.OS -eq 'macos') { $gb = [double](& sysctl -n hw.memsize) / 1GB }
        else { $kb = (Get-Content /proc/meminfo | Select-String '^MemTotal:\s+(\d+)').Matches[0].Groups[1].Value; $gb = [double]$kb / 1MB }
    } catch { }
    $script:FkRam = [int][math]::Round($gb); $script:FkRam
}

# Graphics memory a model can use. NVIDIA: nvidia-smi (all systems). Apple Silicon: memory is shared, and macOS lets the
# GPU use about two thirds of it by default. AMD on Linux: amdgpu's sysfs. Windows AMD/Intel: the driver's report, for a
# card of its own only: built-in graphics (Intel UHD/Iris, Radeon Vega/780M, Intel Arc without a model number) share the
# RAM and Ollama leaves them out by default, so they count as 0 and models run on the processor.
# Seen 2026-12-18: with the RTX card pulled, nvidia-smi was still installed and printed an error instead of a number;
# casting that to [double] threw, and model selection and test-platform.ps1 stopped there. Only lines that are
# numbers count now, and nothing here throws. OCC_VRAM_GB = a number sets it by hand (tests, or to override a report).
function Get-VramGB {
    $ErrorActionPreference = 'Continue'
    if ($null -ne $script:FkVram) { return $script:FkVram }
    $script:FkVram = 0
    if ("$env:OCC_VRAM_GB" -match '^\s*\d+(\.\d+)?\s*$') { $script:FkVram = [int][math]::Floor([double]$env:OCC_VRAM_GB); return $script:FkVram }
    try { $script:FkVram = Get-NvidiaVramGB } catch { $script:FkVram = 0 }
    if (-not $script:FkVram) {
        try {
            $p = Get-KitPlatform
            if ($p.OS -eq 'macos' -and $p.Arch -eq 'arm64') { $script:FkVram = [int][math]::Floor((Get-RamGB) * 0.66) }
            elseif ($p.OS -eq 'linux') {
                $t = Get-ChildItem /sys/class/drm/card*/device/mem_info_vram_total -ErrorAction SilentlyContinue |
                     ForEach-Object { [double](Get-Content $_.FullName) } | Measure-Object -Maximum
                if ($t.Maximum) { $script:FkVram = [int][math]::Floor($t.Maximum / 1GB) }
            }
            elseif ($p.IsWindows) {
                $a = Get-CimInstance Win32_VideoController -ErrorAction Stop | Where-Object { (Get-GpuKind $_.Name) -eq 'card' -and $_.Name -notmatch 'NVIDIA' } |
                     Measure-Object AdapterRAM -Maximum
                if ($a.Maximum) { $script:FkVram = [int][math]::Floor($a.Maximum / 1GB) }   # Windows caps this report at 4GB
            }
        } catch { $script:FkVram = 0 }
    }
    $script:FkVram
}
# NVIDIA memory in GB from nvidia-smi, or 0: no nvidia-smi, a non-zero exit, or text that isn't a number (driver
# installed with the card removed: "NVIDIA-SMI has failed because it couldn't communicate with the NVIDIA driver").
function Get-NvidiaVramGB {
    $ErrorActionPreference = 'Continue'
    $exe = Get-Command nvidia-smi -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $exe) { return 0 }
    $out = @(); $code = 1
    try { $out = @(& $exe.Source --query-gpu=memory.total --format=csv,noheader,nounits 2>$null); $code = $LASTEXITCODE } catch { return 0 }
    if ($code -ne 0) { return 0 }
    $mb = @($out | ForEach-Object { "$_".Trim() } | Where-Object { $_ -match '^\d+(\.\d+)?$' } | ForEach-Object { [double]$_ })
    if (-not $mb.Count) { return 0 }
    [int][math]::Round((($mb | Measure-Object -Sum).Sum) / 1024)
}
# A graphics adapter's name -> 'card' (memory of its own, models can run on it), 'built-in' (shares the RAM) or 'none'
# (a remote-desktop or basic display driver). Same rule as occ_agent.py gpu_kind; guards_test.py checks they agree.
function Get-GpuKind([string]$Name) {
    $n = "$Name"
    if (-not $n.Trim() -or $n -match '(?i)basic display|basic render|remote display|indirect display|virtual|hyper-v|vmware|parsec|citrix') { return 'none' }
    if ($n -match '(?i)nvidia|geforce|quadro|tesla|rtx|radeon\s*(\(tm\)\s*)?(rx|pro|vii)|firepro|arc(\(tm\))?\s*[ab]\d') { return 'card' }
    if ($n -match '(?i)intel|uhd|iris|radeon|vega|adreno|apple|mali') { return 'built-in' }
    'card'
}
# One plain line about the graphics, for test-platform.ps1 and the status page.
function Get-GpuSummary {
    $ErrorActionPreference = 'Continue'
    $v = Get-VramGB
    $names = @()
    try { if ((Get-KitPlatform).IsWindows) { $names = @(Get-CimInstance Win32_VideoController -ErrorAction Stop | ForEach-Object { [string]$_.Name } | Where-Object { $_ }) } } catch { }
    $list = if ($names.Count) { ($names | ForEach-Object { "$_ ($(Get-GpuKind $_))" }) -join ', ' } else { 'graphics not listed' }
    if ($v -ge 2) { "$list; models can use $v GB of graphics memory" } else { "$list; no graphics card for models, so they run on the processor" }
}

# Ollama models already in another kit folder (the unpacked folder the installer runs from, or a USB stick), brought
# into this kit so nothing is downloaded twice (asked 2026-12-19: "I'd prefer it move them rather than redownloading
# gigs of data"). Same drive: moved (instant, no extra space). Another drive: copied, so a USB stick keeps its own
# models; skipped when that would leave under 2 GB free. Files already here are kept. Blobs go first and the
# manifests (which name the blobs) last, so a stop halfway never leaves a model listed without its data.
# -> Files, GB, How ('moved' | 'copied' | '' when there was nothing to bring), Skipped (why not, or '').
function Move-KitModels([string]$From, [string]$To, [switch]$Copy) {
    $r = [pscustomobject]@{ Files = 0; GB = 0; How = ''; Skipped = '' }
    if (-not $From -or -not $To -or -not (Test-Path -LiteralPath (Join-Path $From 'manifests') -PathType Container)) { return $r }
    $From = [IO.Path]::GetFullPath($From).TrimEnd('\', '/'); $To = [IO.Path]::GetFullPath($To).TrimEnd('\', '/')
    if ($From -ieq $To) { return $r }
    $move = ([IO.Path]::GetPathRoot($From) -ieq [IO.Path]::GetPathRoot($To)) -and -not $Copy
    $todo = @(Get-ChildItem -LiteralPath $From -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
        $rel = $_.FullName.Substring($From.Length).TrimStart('\', '/')
        if ($rel -notmatch '^(blobs|manifests)[\\/]') { return }
        $dest = Join-Path $To $rel
        if (-not (Test-Path -LiteralPath $dest)) { [pscustomobject]@{ File = $_; Dest = $dest; Last = [bool]($rel -match '^manifests') } }
    } | Sort-Object Last)
    if (-not $todo.Count) { return $r }
    $bytes = [double](($todo | ForEach-Object { $_.File.Length } | Measure-Object -Sum).Sum)
    if (-not $move) {
        New-Item -ItemType Directory -Force $To | Out-Null
        $free = try { (New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($To))).AvailableFreeSpace } catch { [double]::MaxValue }
        if ($free - $bytes -lt 2GB) { $r.Skipped = ('copying them needs {0:N1} GB and leaves under 2 GB free' -f ($bytes / 1GB)); return $r }
    }
    foreach ($t in $todo) {
        New-Item -ItemType Directory -Force (Split-Path $t.Dest) | Out-Null
        if ($move) { Move-Item -LiteralPath $t.File.FullName -Destination $t.Dest } else { Copy-Item -LiteralPath $t.File.FullName -Destination $t.Dest }
        $r.Files++
    }
    $r.GB = [math]::Round($bytes / 1GB, 1); $r.How = $(if ($move) { 'moved' } else { 'copied' })
    $r
}

# Citrix and remote desktops often block copy and paste (asked 2026-12-21: "a detected or selectable shared drive
# should be selectable so file i/o can happen"). Text and files then go through a folder both sides can see: a
# mapped network drive (the same share inside the session), or a folder on this PC that Citrix's client drive mapping
# shows inside the session as \\Client\<letter>$\... Get-SharedDrives lists the candidates; Get-InsidePath says
# where a folder here is seen from inside the session. Same rule as occ_agent.py inside_path.
function Get-SharedDrives {
    $ErrorActionPreference = 'Continue'
    $out = @()
    try {
        foreach ($d in @(Get-CimInstance Win32_LogicalDisk -ErrorAction Stop | Where-Object { $_.DriveType -in 3, 4 })) {
            $root = "$($d.DeviceID)\"
            $net = $d.DriveType -eq 4
            $out += [pscustomobject]@{ path = $root; kind = $(if ($net) { 'network' } else { 'local' })
                                       label = $(if ($net) { "$root (network: $($d.ProviderName))" } else { "$root (this PC: Citrix shows it as \\Client\$($d.DeviceID.TrimEnd(':'))$)" })
                                       inside = (Get-InsidePath $root $(if ($net) { [string]$d.ProviderName } else { '' })) }
        }
    } catch { }
    $out | Sort-Object @{ Expression = { $_.kind -ne 'network' } }, path
}
function Get-InsidePath([string]$Path, [string]$Unc = '') {
    $p = "$Path".Trim()
    if (-not $p) { return '' }
    if ($p -match '^\\\\') { return $p }                                   # a share: the same path inside
    if ($p -match '^([A-Za-z]):\\?(.*)$') {
        $rest = $Matches[2]
        if ($Unc) { return (($Unc.TrimEnd('\') + '\' + $rest).TrimEnd('\')) }   # a mapped drive: its share
        return ('\\Client\' + $Matches[1].ToUpper() + '$\' + $rest).TrimEnd('\')  # this PC's disk, through Citrix
    }
    $p
}

# ---- desktop ------------------------------------------------------------------------------
function Open-KitUrl([string]$Url) {
    $p = Get-KitPlatform
    if ($p.IsWindows) { Start-Process $Url }
    elseif ($p.OS -eq 'macos') { & open $Url }
    else { & xdg-open $Url 2>$null | Out-Null }
}

# Downloaded programs: Windows marks them (SmartScreen), macOS quarantines them (Gatekeeper) and Apple Silicon refuses
# any program with no signature at all; exFAT/zip can drop the execute bit on Linux/macOS. This undoes the marks only;
# the checksum check in setup is what makes a file trustworthy.
function Unblock-KitFiles([string]$Dir) {
    $p = Get-KitPlatform
    if (-not (Test-Path $Dir)) { return }
    if ($p.IsWindows) {
        # Never stops on a folder it can't read (an old engine's private keys, say), and leaves out what can't carry
        # a download mark but can hold many GB: models (Ollama writes those itself), logs, the archive.
        $top = Get-ChildItem $Dir -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -notin 'models', 'logs', '_archive' }
        @($top | Where-Object { -not $_.PSIsContainer }) + @($top | Where-Object { $_.PSIsContainer } | ForEach-Object {
            Get-ChildItem $_.FullName -Recurse -File -Force -ErrorAction SilentlyContinue }) |
            Where-Object { $_ } | Unblock-File -ErrorAction SilentlyContinue
        return
    }
    & chmod -R u+x $Dir 2>$null
    if ($p.OS -eq 'macos') {
        & xattr -dr com.apple.quarantine $Dir 2>$null
        Get-ChildItem $Dir -Recurse -File | Where-Object { $_.Extension -in '', '.dylib', '.so' } | ForEach-Object {
            & codesign -v $_.FullName 2>$null
            if ($LASTEXITCODE -ne 0) { & codesign -s - --force $_.FullName 2>$null }   # ad-hoc: only where unsigned
        }
    }
}

# ---- schedules (per-user: no admin/root on any system) ------------------------------------
# A schedule runs:  <shell> <kit>/openadapt/ask.ps1 -Journey <id> -Values <file> -Scheduled
function Get-KitShell {
    $p = Get-KitPlatform
    if ($p.IsWindows) { return 'powershell.exe' }
    $own = Find-KitExe 'pwsh'
    if ($own) { return $own }
    'pwsh'
}
function Register-KitSchedule {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Journey, [Parameter(Mandatory)][string]$ValuesFile,
          [Parameter(Mandatory)][string]$At, [string[]]$Days, [string]$Description = '')
    $p = Get-KitPlatform
    $ask = Join-Path $script:OaRoot 'ask.ps1'
    $h, $m = $At.Split(':') | ForEach-Object { [int]$_ }
    $dayNum = @{ Sun = 0; Mon = 1; Tue = 2; Wed = 3; Thu = 4; Fri = 5; Sat = 6 }
    if ($p.IsWindows) {
        $arg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ask`" -Journey $Journey -Values `"$ValuesFile`" -Scheduled"
        $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg -WorkingDirectory $script:OaRoot
        $time = (Get-Date).Date.AddHours($h).AddMinutes($m)
        $trigger = if ($Days) { New-ScheduledTaskTrigger -Weekly -DaysOfWeek ($Days | ForEach-Object { [DayOfWeek]$dayNum[$_] }) -At $time }
                   else { New-ScheduledTaskTrigger -Daily -At $time }
        $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 1) -MultipleInstances IgnoreNew
        Register-ScheduledTask -TaskName $Name -TaskPath '\OCC\' -Action $action -Trigger $trigger -Settings $set -Description $Description -Force | Out-Null
    }
    elseif ($p.OS -eq 'macos') {
        $label = "com.occ.$($Name -replace '[^\w.-]', '-')"
        $plist = Join-Path $HOME "Library/LaunchAgents/$label.plist"
        $esc = { param($s) [Security.SecurityElement]::Escape($s) }
        $cal = if ($Days) { ($Days | ForEach-Object { "<dict><key>Weekday</key><integer>$($dayNum[$_])</integer><key>Hour</key><integer>$h</integer><key>Minute</key><integer>$m</integer></dict>" }) -join '' }
               else { "<dict><key>Hour</key><integer>$h</integer><key>Minute</key><integer>$m</integer></dict>" }
        $xml = @"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$label</string>
<key>ProgramArguments</key><array><string>$(& $esc (Get-KitShell))</string><string>-NoProfile</string><string>-File</string><string>$(& $esc $ask)</string><string>-Journey</string><string>$(& $esc $Journey)</string><string>-Values</string><string>$(& $esc $ValuesFile)</string><string>-Scheduled</string></array>
<key>WorkingDirectory</key><string>$(& $esc $script:OaRoot)</string>
<key>StartCalendarInterval</key><array>$cal</array>
</dict></plist>
"@
        New-Item -ItemType Directory -Force (Split-Path $plist) | Out-Null
        [IO.File]::WriteAllText($plist, $xml, (New-Object Text.UTF8Encoding($false)))
        & launchctl unload $plist 2>$null; & launchctl load $plist
    }
    else {
        if (-not (Get-Command crontab -ErrorAction SilentlyContinue)) { throw "This system has no 'crontab' for scheduling (install cron, e.g. 'cronie')." }
        $dow = if ($Days) { ($Days | ForEach-Object { $dayNum[$_] }) -join ',' } else { '*' }
        $line = "$m $h * * $dow `"$(Get-KitShell)`" -NoProfile -File `"$ask`" -Journey $Journey -Values `"$ValuesFile`" -Scheduled # occ:$Name"
        $cur = @(& crontab -l 2>$null | Where-Object { $_ -notmatch "# occ:$([regex]::Escape($Name))$" })
        (@($cur) + $line) -join "`n" | & crontab -
    }
}
function Unregister-KitSchedule([string]$Name) {
    $p = Get-KitPlatform
    if ($p.IsWindows) {
        $t = @(Get-ScheduledTask -TaskName $Name -ErrorAction SilentlyContinue | Where-Object { $_.TaskPath -in '\OCC\', '\FieldKit\' })
        if (-not $t) { throw "No schedule named '$Name'." }
        $t | ForEach-Object { Unregister-ScheduledTask -TaskName $_.TaskName -TaskPath $_.TaskPath -Confirm:$false }
    }
    elseif ($p.OS -eq 'macos') {
        $plist = Join-Path $HOME "Library/LaunchAgents/com.occ.$($Name -replace '[^\w.-]', '-').plist"
        if (Test-Path $plist) { & launchctl unload $plist 2>$null; Remove-Item $plist }
    }
    elseif (Get-Command crontab -ErrorAction SilentlyContinue) {
        $cur = @(& crontab -l 2>$null | Where-Object { $_ -notmatch "# occ:$([regex]::Escape($Name))$" })
        ($cur -join "`n") | & crontab -
    }
}
function Get-KitSchedules {
    $p = Get-KitPlatform
    if ($p.IsWindows) {
        # \OCC\ in Task Scheduler; \FieldKit\ holds schedules made before the rename (they still work while the old path exists).
        @(Get-ScheduledTask -TaskPath '\OCC\' -ErrorAction SilentlyContinue) + @(Get-ScheduledTask -TaskPath '\FieldKit\' -ErrorAction SilentlyContinue) | Where-Object { $_ } | ForEach-Object {
            $i = $_ | Get-ScheduledTaskInfo
            $argText = [string]$_.Actions[0].Arguments
            $file = [regex]::Match($argText, '-File "([^"]+)"').Groups[1].Value
            [pscustomobject]@{ Name = $_.TaskName; Journey = ($argText -replace '.*-Journey (\S+).*', '$1'); Next = $i.NextRunTime; Last = $i.LastRunTime
                               Broken = [bool]($file -and -not (Test-Path $file)); Legacy = ($_.TaskPath -eq '\FieldKit\') }
        }
    }
    elseif ($p.OS -eq 'macos') {
        Get-ChildItem (Join-Path $HOME 'Library/LaunchAgents') -Filter 'com.occ.*.plist' -ErrorAction SilentlyContinue | ForEach-Object {
            $x = Get-Content $_.FullName -Raw
            [pscustomobject]@{ Name = ($_.BaseName -replace '^com\.occ\.', ''); Journey = ([regex]::Match($x, '<string>-Journey</string><string>([^<]+)').Groups[1].Value); Next = ''; Last = '' }
        }
    }
    else {
        if (-not (Get-Command crontab -ErrorAction SilentlyContinue)) { return }   # no cron on this system: nothing scheduled
        @(& crontab -l 2>$null) | Where-Object { $_ -match '# occ:(.+)$' } | ForEach-Object {
            [pscustomobject]@{ Name = ([regex]::Match($_, '# occ:(.+)$').Groups[1].Value); Journey = ([regex]::Match($_, '-Journey (\S+)').Groups[1].Value); Next = ($_ -split '\s+')[0..4] -join ' '; Last = '' }
        }
    }
}

# ---- organization policy ----------------------------------------------------------------------
# IT can limit what Open Cruise Control may do on their machines, without touching the stick:
#   Windows  %ProgramData%\OCC\policy.json      macOS /Library/Application Support/OCC/policy.json      Linux /etc/occ/policy.json
# (folders standard users can read but not change). A policy.json next to this file applies too, e.g. for a team stick.
# When both exist, the stricter value of each setting wins. Keys (all optional):
#   unattended           false = nothing runs without a person approving it (watcher and schedules only suggest)
#   max_runs_per_hour    cap on unattended runs
#   tasks_allow          only these task ids are offered          tasks_block   these task ids are never offered
#   notify_allow         notice services allowed, by scheme: ["mailto", "msteams", "file", "console"]
#   teach_allow_domains  (v6 browser teaching; not used since v7.1. To switch recording off, leave "record" out of tasks_allow)
#   sources_allow        message sources the watcher may use: ["ms365", "outlook", "folder"]
#   message              text shown on the page, e.g. "Managed by Contoso IT - questions: helpdesk@contoso.com"
#   admin                false = admin mode (admin-task.ps1: one task run as administrator after Windows' prompt) is off
function Get-KitPolicy {
    if ($null -ne $script:FkPolicy) { return $script:FkPolicy }
    $p = Get-KitPlatform
    $machine = if ($p.IsWindows) { Join-Path $env:ProgramData 'OCC/policy.json' } elseif ($p.OS -eq 'macos') { '/Library/Application Support/OCC/policy.json' } else { '/etc/occ/policy.json' }
    $files = @($machine, (Join-Path $script:OaRoot 'policy.json')) | Where-Object { $_ -and (Test-Path $_) }
    $pol = [ordered]@{ managed = $false; sources = @(); unattended = $true; max_runs_per_hour = $null; tasks_allow = $null; tasks_block = @()
                       notify_allow = $null; teach_allow_domains = $null; sources_allow = $null; updates = $true; admin = $true; message = '' }
    foreach ($f in $files) {
        try { $j = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } catch { Write-Warning "Ignoring unreadable policy file $f"; continue }
        $pol.managed = $true; $pol.sources += $f
        if ($j.PSObject.Properties['unattended'] -and -not $j.unattended) { $pol.unattended = $false }
        if ($j.max_runs_per_hour) { $pol.max_runs_per_hour = if ($null -eq $pol.max_runs_per_hour) { [int]$j.max_runs_per_hour } else { [math]::Min($pol.max_runs_per_hour, [int]$j.max_runs_per_hour) } }
        foreach ($k in 'tasks_allow', 'notify_allow', 'teach_allow_domains', 'sources_allow') {     # lists that allow: intersect
            if ($j.PSObject.Properties[$k]) { $v = @($j.$k); $pol[$k] = if ($null -eq $pol[$k]) { $v } else { @($pol[$k] | Where-Object { $v -contains $_ }) } }
        }
        if ($j.tasks_block) { $pol.tasks_block += @($j.tasks_block) }
        if ($j.PSObject.Properties['updates'] -and -not $j.updates) { $pol.updates = $false }      # no update checks or updates
        if ($j.PSObject.Properties['admin'] -and -not $j.admin) { $pol.admin = $false }            # no admin mode
        if ($j.message) { $pol.message = (@($pol.message, [string]$j.message) | Where-Object { $_ }) -join ' ' }
    }
    $script:FkPolicy = [pscustomobject]$pol
    $script:FkPolicy
}
function Test-PolicyTask([string]$Id) {
    $pol = Get-KitPolicy
    # Names may use wildcards ("learned-*"). A saved worked-out task runs the same agent, so blocking
    # figure-it-out blocks those too.
    $ids = @($Id) + $(if ($Id -like 'learned-*') { 'figure-it-out' } else { @() })
    foreach ($i in $ids) {
        if (@($pol.tasks_block | Where-Object { $_ -and $i -like $_ }).Count) { return $false }
        if ($null -ne $pol.tasks_allow -and -not @($pol.tasks_allow | Where-Object { $_ -and $i -like $_ }).Count) { return $false }
    }
    $true
}
function Test-PolicyUrl([string]$Url) {
    $pol = Get-KitPolicy
    if ($null -eq $pol.teach_allow_domains) { return $true }
    $h = try { ([uri]$Url).Host.ToLower() } catch { return $false }
    [bool](@($pol.teach_allow_domains) | Where-Object { $h -like ([string]$_).ToLower() -or $h -eq ([string]$_).ToLower().TrimStart('*', '.') })
}

# Portable apps OCC can start (the tray's Portable apps menu; the agent's own list is occ_agent.py portable_apps, same
# rule): <kit drive>\PortableApps\*\App\AppInfo\appinfo.ini ([Details] Name, Category; [Control] Start, relative to
# the app's folder), plus every .exe in the folders settings.json "portable_apps" lists. -Cache keeps the list in a
# file for a day so opening the menu doesn't walk a USB drive each time. -> name, category, exe
function Get-PortableApps([string]$Cache = '', [switch]$Fresh) {
    if ($Cache -and -not $Fresh -and (Test-Path $Cache) -and ((Get-Date) - (Get-Item $Cache).LastWriteTime).TotalHours -lt 24) {
        $c = try { @(Get-Content $Cache -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { $null }
        if ($c) { return @($c | Where-Object { $_ -and $_.exe }) }
    }
    $here = $PSScriptRoot
    $roots = @(); $drive = [IO.Path]::GetPathRoot($here); if ($drive) { $roots += (Join-Path $drive 'PortableApps') }
    $extra = try { @((Get-Content (Join-Path $here 'settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json).portable_apps | Where-Object { $_ -is [string] }) } catch { @() }
    $out = New-Object System.Collections.ArrayList
    foreach ($root in $roots) {
        if (-not (Test-Path $root)) { continue }
        foreach ($app in Get-ChildItem $root -Directory -ErrorAction SilentlyContinue | Sort-Object Name) {
            $ini = Join-Path $app.FullName 'App\AppInfo\appinfo.ini'
            if (-not (Test-Path $ini)) { continue }
            $sec = ''; $v = @{}
            foreach ($l in Get-Content $ini -Encoding UTF8 -ErrorAction SilentlyContinue) {
                if ($l -match '^\s*\[(.+?)\]') { $sec = $Matches[1]; continue }
                if ($l -match '^\s*([^=;]+?)\s*=\s*(.*?)\s*$') { $v["$sec.$($Matches[1])"] = $Matches[2] }
            }
            if (-not $v['Control.Start']) { continue }
            $null = $out.Add([pscustomobject][ordered]@{ name = $(if ($v['Details.Name']) { $v['Details.Name'] } else { $app.Name })
                                                         category = $(if ($v['Details.Category']) { $v['Details.Category'] } else { 'Utilities' })
                                                         exe = (Join-Path $app.FullName $v['Control.Start']) })
        }
    }
    foreach ($f in $extra) {
        if (-not (Test-Path $f)) { continue }
        foreach ($e in Get-ChildItem $f -Filter *.exe -File -ErrorAction SilentlyContinue | Sort-Object Name) {
            $null = $out.Add([pscustomobject][ordered]@{ name = $e.BaseName; category = 'Tools'; exe = $e.FullName })
        }
    }
    if ($Cache) { try { [IO.File]::WriteAllText($Cache, (ConvertTo-Json @($out) -Depth 3), (New-Object Text.UTF8Encoding($false))) } catch { } }
    @($out)
}
