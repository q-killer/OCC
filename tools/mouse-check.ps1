<#
  mouse-check.ps1 - why does the mouse misclick? Read-only, no admin. Lists pointing devices and their drivers (and who
  signed them), mouse software that is installed or running (Razer Synapse, OpenRazer ports, Interception, X-Mouse
  Button Control, AutoHotkey, debounce tools), and the Windows settings that affect clicking and dragging
  (ClickLock, double-click speed and area, drag threshold, button swap, pointer precision).
  Report: logs\mouse-check.txt
#>
$ErrorActionPreference = 'Continue'
$Kit = Split-Path $PSScriptRoot -Parent
$log = Join-Path $Kit 'logs\mouse-check.txt'
Set-Content -Path $log -Value $null
function Say($m) { Write-Host $m; Add-Content -Path $log -Value ([string]$m) }       # written as it goes
Say "Mouse check $((Get-Date).ToString('yyyy-MM-dd HH:mm')) on $env:COMPUTERNAME"

Say ''; Say '== Pointing devices (connected) and their drivers'
$devs = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.Class -in 'Mouse', 'HIDClass', 'Keyboard' -and ($_.Class -eq 'Mouse' -or $_.InstanceId -match 'VID_1532') })
foreach ($d in $devs | Sort-Object Class, FriendlyName) {
    $p = @{}
    foreach ($k in 'DEVPKEY_Device_DriverProvider', 'DEVPKEY_Device_DriverVersion', 'DEVPKEY_Device_DriverInfPath', 'DEVPKEY_Device_DriverDate', 'DEVPKEY_Device_Service', 'DEVPKEY_Device_LowerFilters', 'DEVPKEY_Device_UpperFilters') {
        try { $v = (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName $k -ErrorAction Stop).Data; if ($v) { $p[$k -replace 'DEVPKEY_Device_', ''] = ($v -join ',') } } catch { }
    }
    Say ("{0,-9} {1,-40} {2}  [{3}]" -f $d.Class, $d.FriendlyName, $d.Status, $d.InstanceId)
    Say ("          driver: {0} {1} ({2}) {3}  service: {4}{5}{6}" -f $p.DriverProvider, $p.DriverVersion, $p.DriverInfPath, $(if ($p.DriverDate) { ([datetime]$p.DriverDate).ToString('yyyy-MM-dd') }), $p.Service,
        $(if ($p.UpperFilters) { "  upper filters: $($p.UpperFilters)" }), $(if ($p.LowerFilters) { "  lower filters: $($p.LowerFilters)" }))
}
# filter drivers on the whole mouse class (Interception, Razer, vendor tools hook in here)
$cls = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e96f-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue
Say "Mouse class filters: upper=$(@($cls.UpperFilters) -join ',')  lower=$(@($cls.LowerFilters) -join ',')"

Say ''; Say '== Driver packages from Razer / mouse tools in the driver store'
$infs = Get-ChildItem "$env:SystemRoot\INF\oem*.inf" -ErrorAction SilentlyContinue | Where-Object { Select-String -Path $_.FullName -Pattern 'Razer|1532|Interception|openrazer|mouse' -Quiet -SimpleMatch:$false }
foreach ($i in $infs) {
    $t = Get-Content $i.FullName -TotalCount 60 -ErrorAction SilentlyContinue
    $prov = ($t | Select-String '^\s*Provider\s*=' | Select-Object -First 1) -replace '^\s*Provider\s*=\s*', ''
    $ver = ($t | Select-String '^\s*DriverVer' | Select-Object -First 1) -replace '^\s*DriverVer\s*=\s*', ''
    $cls2 = ($t | Select-String '^\s*Class\s*=' | Select-Object -First 1) -replace '^\s*Class\s*=\s*', ''
    if ("$prov$cls2" -match 'Razer|Interception|Mouse|HID|%') { Say ("  {0,-14} class {1,-10} provider {2}  {3}" -f $i.Name, $cls2, $prov, $ver) }
}
foreach ($svc in 'interception', 'keyboard', 'mouse', 'RzDev_*', 'rzendpt', 'RzCommon', 'RzActionSvc', 'Razer*', 'Rz*') {
    Get-Service -Name $svc -ErrorAction SilentlyContinue | ForEach-Object { Say "  service $($_.Name): $($_.DisplayName) [$($_.Status)]" }
}
foreach ($drv in 'interception', 'mouse', 'keyboard') {
    $k = "HKLM:\SYSTEM\CurrentControlSet\Services\$drv"
    if (Test-Path $k) { Say "  kernel driver $drv : $((Get-ItemProperty $k).ImagePath)" }
}

Say ''; Say '== Mouse software installed'
$pat = 'Razer|Synapse|OpenRazer|Polychromatic|razer-?win|Interception|X-Mouse|AutoHotkey|DoubleClick|Debounce|Mouse ?Fix|OpenRGB|SignalRGB|Logitech|Steelseries|piper|libratbag|Mouse Without'
$seen = @{}
foreach ($root in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall') {
    foreach ($k in Get-ChildItem $root -ErrorAction SilentlyContinue) {
        $p = Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue
        if ($p.DisplayName -match $pat -and -not $seen[$p.DisplayName]) { $seen[$p.DisplayName] = 1; Say "  $($p.DisplayName) $($p.DisplayVersion)  [$($p.Publisher)]  $($p.InstallLocation)" }
    }
}
foreach ($d in "$env:ProgramFiles\Razer", "${env:ProgramFiles(x86)}\Razer", "$env:LOCALAPPDATA\Razer", "$env:ProgramData\Razer", "$env:USERPROFILE\scoop\apps\autohotkey", "$env:ProgramFiles\AutoHotkey", "$env:ProgramFiles\OpenRGB") {
    if (Test-Path $d) { Say "  folder: $d" }
}
Get-AppxPackage -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'Razer|Synapse|AutoHotkey|Mouse' } | ForEach-Object { Say "  store app: $($_.Name) $($_.Version)" }

Say ''; Say '== Mouse programs running and starting with Windows'
Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match 'Razer|Rz|Synapse|AutoHotkey|XMouse|DoubleClick|Debounce|OpenRGB|Interception|mouse' } |
    ForEach-Object { Say "  running: $($_.ProcessName) ($($_.Id)) $($_.Path)" }
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'click-steady\.ps1' -and $_.CommandLine -notmatch 'measure' } |
    ForEach-Object { Say "  running: Click Steady (the kit's debounce, pid $($_.ProcessId))" }
$cs = Join-Path ([Environment]::GetFolderPath('Startup')) 'Click Steady (OCC).lnk'
if (Test-Path $cs) { Say "  starts with Windows: Click Steady (OCC) (Startup folder)" }
foreach ($k in 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run') {
    $p = Get-ItemProperty $k -ErrorAction SilentlyContinue
    if ($p) { $p.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' -and "$($_.Name) $($_.Value)" -match $pat } | ForEach-Object { Say "  starts with Windows: $($_.Name) = $($_.Value)" } }
}
Get-ChildItem "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup" -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $pat } | ForEach-Object { Say "  startup folder: $($_.Name)" }

Say ''; Say '== Windows click and drag settings (current user)'
Add-Type -Namespace Occ -Name Spi -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SystemParametersInfo(int a, int b, ref int c, int d);
[DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
[DllImport("user32.dll")] public static extern int GetDoubleClickTime();
'@
$v = 0; [void][Occ.Spi]::SystemParametersInfo(0x101E, 0, [ref]$v, 0); $clickLock = $v       # SPI_GETMOUSECLICKLOCK
$v = 0; [void][Occ.Spi]::SystemParametersInfo(0x2008, 0, [ref]$v, 0); $clickLockMs = $v     # SPI_GETMOUSECLICKLOCKTIME
$m = Get-ItemProperty 'HKCU:\Control Panel\Mouse' -ErrorAction SilentlyContinue
Say "  ClickLock: $(if ($clickLock) { "ON ($clickLockMs ms) <- holding the button locks it down: drags stick or drop" } else { 'off' })"
Say "  Double-click time: $([Occ.Spi]::GetDoubleClickTime()) ms   double-click area: $([Occ.Spi]::GetSystemMetrics(36))x$([Occ.Spi]::GetSystemMetrics(37)) px"
Say "  Drag starts after: $([Occ.Spi]::GetSystemMetrics(68))x$([Occ.Spi]::GetSystemMetrics(69)) px of movement"
Say "  Buttons swapped: $(if ([Occ.Spi]::GetSystemMetrics(23)) { 'YES' } else { 'no' })   Enhance pointer precision: $(if ($m.MouseSpeed -eq '0') { 'off' } else { 'on' })   speed $($m.MouseSensitivity)/20"
Say "  Mouse keys / filter keys: $((Get-ItemProperty 'HKCU:\Control Panel\Accessibility\MouseKeys' -ErrorAction SilentlyContinue).Flags) / $((Get-ItemProperty 'HKCU:\Control Panel\Accessibility\Keyboard Response' -ErrorAction SilentlyContinue).Flags)"
Say ''; Say 'Read-only: nothing was changed.'
