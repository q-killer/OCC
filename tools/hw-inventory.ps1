<#
  hw-inventory.ps1 - one report per machine: model, serials, BIOS, CPU, RAM slots, disks and their health, GPU, battery
  wear, network adapters, Windows build. Read-only, no admin. For site visits, asset lists and closeout notes.
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\hw-inventory.ps1        (or double-click hw-inventory.bat)
  Report: logs\inventory\<PC>-<date>.txt and .json.  Fields that need admin (SMART counters) say so instead of guessing.
#>
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$Kit = Split-Path $PSScriptRoot -Parent
$Out = Join-Path $Kit 'logs\inventory'; New-Item -ItemType Directory -Force $Out | Out-Null
function Cim([string]$c, [string]$ns = 'root\cimv2') { @(Get-CimInstance -ClassName $c -Namespace $ns -ErrorAction SilentlyContinue) }
function GB($b) { if ($b) { [math]::Round([double]$b / 1GB, 1) } else { $null } }

$cs = Cim Win32_ComputerSystem | Select-Object -First 1
$bios = Cim Win32_BIOS | Select-Object -First 1
$board = Cim Win32_BaseBoard | Select-Object -First 1
$encl = Cim Win32_SystemEnclosure | Select-Object -First 1
$os = Cim Win32_OperatingSystem | Select-Object -First 1
$prod = Cim Win32_ComputerSystemProduct | Select-Object -First 1
$maxKB = (Cim Win32_PhysicalMemoryArray | Measure-Object MaxCapacityEx -Sum).Sum   # KB
$cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue

$inv = [ordered]@{
    when = (Get-Date).ToString('s'); pc = $env:COMPUTERNAME; user = $env:USERNAME
    system = [ordered]@{
        maker = $cs.Manufacturer; model = $cs.Model; sku = $cs.SystemSKUNumber; serial = $bios.SerialNumber; uuid = $prod.UUID
        chassis = (@($encl.ChassisTypes) -join ','); board = "$($board.Manufacturer) $($board.Product)".Trim(); boardSerial = $board.SerialNumber
        bios = "$($bios.Manufacturer) $($bios.SMBIOSBIOSVersion)".Trim(); biosDate = $(if ($bios.ReleaseDate) { $bios.ReleaseDate.ToString('yyyy-MM-dd') })
        domain = $(if ($cs.PartOfDomain) { $cs.Domain } else { "workgroup $($cs.Workgroup)" })
    }
    windows = [ordered]@{
        edition = $os.Caption; version = $cv.DisplayVersion; build = "$($os.BuildNumber).$($cv.UBR)"; arch = $os.OSArchitecture
        installed = $(if ($os.InstallDate) { $os.InstallDate.ToString('yyyy-MM-dd') }); lastBoot = $(if ($os.LastBootUpTime) { $os.LastBootUpTime.ToString('yyyy-MM-dd HH:mm') })
    }
    cpu = @(Cim Win32_Processor | ForEach-Object { [ordered]@{ name = ($_.Name -replace '\s+', ' ').Trim(); cores = $_.NumberOfCores; threads = $_.NumberOfLogicalProcessors; mhz = $_.MaxClockSpeed } })
    ram = [ordered]@{
        totalGB = GB $cs.TotalPhysicalMemory
        slots = (Cim Win32_PhysicalMemoryArray | Measure-Object MemoryDevices -Sum).Sum
        maxGB = $null
        sticks = @(Cim Win32_PhysicalMemory | ForEach-Object { [ordered]@{ slot = $_.DeviceLocator; gb = GB $_.Capacity; mhz = $_.ConfiguredClockSpeed; maker = $_.Manufacturer; part = "$($_.PartNumber)".Trim(); serial = $_.SerialNumber } })
    }
    disks = @(Get-PhysicalDisk -ErrorAction SilentlyContinue | Sort-Object DeviceId | ForEach-Object {
        $d = $_; $rel = $null
        try { $rel = $d | Get-StorageReliabilityCounter -ErrorAction Stop } catch { }
        [ordered]@{
            name = $d.FriendlyName; serial = "$($d.SerialNumber)".Trim().TrimEnd('.'); type = "$($d.MediaType)"; bus = "$($d.BusType)"; gb = GB $d.Size
            health = "$($d.HealthStatus)"; status = (@($d.OperationalStatus) -join ',')
            wearPct = $(if ($rel) { $rel.Wear }); tempC = $(if ($rel) { $rel.Temperature }); powerOnHours = $(if ($rel) { $rel.PowerOnHours })
            readErrors = $(if ($rel) { $rel.ReadErrorsUncorrected }); smart = $(if ($rel) { 'read' } else { 'needs admin' })
        } })
    volumes = @(Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -and $_.Size } | Sort-Object DriveLetter | ForEach-Object {
        [ordered]@{ drive = "$($_.DriveLetter):"; label = $_.FileSystemLabel; fs = $_.FileSystem; gb = GB $_.Size; freeGB = GB $_.SizeRemaining; freePct = [int](100 * $_.SizeRemaining / $_.Size); health = "$($_.HealthStatus)" } })
    gpu = @(Cim Win32_VideoController | ForEach-Object { [ordered]@{ name = $_.Name; driver = $_.DriverVersion; driverDate = $(if ($_.DriverDate) { $_.DriverDate.ToString('yyyy-MM-dd') }); mode = $(if ($_.CurrentHorizontalResolution) { "$($_.CurrentHorizontalResolution)x$($_.CurrentVerticalResolution)" } else { "not in use" }) } })
    network = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.HardwareInterface } | Sort-Object Name | ForEach-Object {
        [ordered]@{ name = $_.Name; device = $_.InterfaceDescription; mac = $_.MacAddress; status = "$($_.Status)"; speed = $_.LinkSpeed; driver = $_.DriverVersion } })
    battery = $null
}
if ($maxKB) { $inv.ram.maxGB = [math]::Round($maxKB / 1MB) }

# battery wear from Windows' own battery report (no admin)
if (Cim Win32_Battery) {
    $xml = Join-Path $env:TEMP 'occ-battery.xml'
    try {
        & powercfg /batteryreport /xml /output $xml 2>&1 | Out-Null
        [xml]$b = Get-Content $xml -Raw
        $inv.battery = @($b.BatteryReport.Batteries.Battery | ForEach-Object {
            $design = [double]$_.DesignCapacity; $full = [double]$_.FullChargeCapacity
            [ordered]@{ name = "$($_.Manufacturer) $($_.Id)".Trim(); designWh = [math]::Round($design / 1000, 1); fullWh = [math]::Round($full / 1000, 1)
                        healthPct = $(if ($design) { [int](100 * $full / $design) }); cycles = $_.CycleCount; chemistry = $_.Chemistry } })
        Remove-Item $xml -Force -ErrorAction SilentlyContinue
    } catch { $inv.battery = 'battery report not available' }
}

# warranty lookup page for the maker (the serial is filled in where the site takes it in the address)
$maker = "$($cs.Manufacturer)"; $sn = "$($bios.SerialNumber)".Trim()
$inv.warranty = switch -Regex ($maker) {
    'Dell'           { "https://www.dell.com/support/home/en-us/product-support/servicetag/$sn" }
    'Lenovo'         { 'https://pcsupport.lenovo.com/us/en/warrantylookup (serial ' + $sn + ')' }
    'HP|Hewlett'     { 'https://support.hp.com/us-en/check-warranty (serial ' + $sn + ')' }
    'Microsoft'      { 'https://mybusinessservice.surface.com (serial ' + $sn + ')' }
    'ASUS'           { 'https://www.asus.com/support/warranty-status-inquiry/ (serial ' + $sn + ')' }
    'Acer'           { 'https://www.acer.com/us-en/support/warranty (serial ' + $sn + ')' }
    default          { "check the maker's support site with serial $sn" }
}

# ---- report ----------------------------------------------------------------------------------------------
$stamp = (Get-Date).ToString('yyyy-MM-dd-HHmm')
$base = Join-Path $Out "$($env:COMPUTERNAME)-$stamp"
[IO.File]::WriteAllText("$base.json", ($inv | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
$s = $inv.system; $w = $inv.windows
$L = @("Hardware inventory: $($env:COMPUTERNAME)  $((Get-Date).ToString('yyyy-MM-dd HH:mm'))", '',
       "System    $($s.maker) $($s.model)$(if ($s.sku) { "  (SKU $($s.sku))" })",
       "Serial    $($s.serial)    board $($s.board) $($s.boardSerial)",
       "BIOS      $($s.bios) ($($s.biosDate))",
       "Windows   $($w.edition) $($w.version), build $($w.build), $($w.arch); installed $($w.installed), last boot $($w.lastBoot)",
       "Network   $($s.domain)", '')
foreach ($c in $inv.cpu) { $L += "CPU       $($c.name)  $($c.cores) cores / $($c.threads) threads" }
$r = $inv.ram
$L += "RAM       $($r.totalGB) GB usable; $(@($r.sticks).Count) of $($r.slots) slots used$(if ($r.maxGB) { ", board max $($r.maxGB) GB" })"
foreach ($k in $r.sticks) { $L += "          $($k.slot): $($k.gb) GB $($k.mhz) MHz $($k.maker) $($k.part)" }
$L += ''
foreach ($d in $inv.disks) {
    $L += "Disk      $($d.name)  $($d.gb) GB $($d.type) $($d.bus)  health: $($d.health)$(if ($d.status -and $d.status -ne 'OK') { " ($($d.status))" })"
    $L += "          serial $($d.serial); " + $(if ($d.smart -eq 'read') { "wear $($d.wearPct)%, $($d.tempC) C, $($d.powerOnHours) h on, $($d.readErrors) uncorrected read errors" } else { 'SMART counters need admin' })
}
foreach ($v in $inv.volumes) { $L += "Volume    $($v.drive) $($v.label) $($v.fs) $($v.gb) GB, $($v.freeGB) GB free ($($v.freePct)%)$(if ($v.freePct -lt 10) { '  << LOW' })" }
$L += ''
foreach ($g in $inv.gpu) { $L += "GPU       $($g.name)  driver $($g.driver) ($($g.driverDate)), $($g.mode)" }
foreach ($n in $inv.network) { $L += "NIC       $($n.name): $($n.device)  $($n.mac)  $($n.status) $($n.speed)" }
if ($inv.battery -is [array]) { foreach ($b in $inv.battery) { $L += "Battery   $($b.name): $($b.fullWh) of $($b.designWh) Wh = $($b.healthPct)% health, $($b.cycles) cycles$(if ($b.healthPct -and $b.healthPct -lt 60) { '  << REPLACE SOON' })" } }
elseif ($inv.battery) { $L += "Battery   $($inv.battery)" } else { $L += 'Battery   none (desktop)' }
$L += '', "Warranty  $($inv.warranty)", '', "Saved $base.txt / .json. Read-only: nothing was changed."
[IO.File]::WriteAllLines("$base.txt", $L)
$L | ForEach-Object { Write-Host $_ }
