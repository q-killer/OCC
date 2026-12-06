<#
  network-survey.ps1 - what is on this network, read-only. No admin, no logins, no changes, nothing left listening.
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\network-survey.ps1        (or double-click network-survey.bat)

  Use it only on networks you own or are allowed to survey. It:
    1. finds devices: Windows' neighbor table + one ping to each address of this PC's own /24 (254 at most)
    2. asks devices that announce themselves (SSDP/UPnP: routers, NAS, TVs, printers) for their model and maker
    3. names the maker from each MAC address (IEEE's public list, downloaded once to logs\cache)
    4. checks a short list of common ports (connect only, 0.4 s each) and reads the title of any web page they serve
  Report: logs\network-survey.txt (to read) and logs\network-survey.json (for the kit).
#>
param([int]$PortTimeoutMs = 400)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Kit = Split-Path $PSScriptRoot -Parent
$Logs = Join-Path $Kit 'logs'; $Cache = Join-Path $Logs 'cache'
New-Item -ItemType Directory -Force $Logs, $Cache | Out-Null
function Say([string]$m) { Write-Host $m }
$t0 = Get-Date

# ---- this PC's network ---------------------------------------------------------------------------------
$route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Sort-Object RouteMetric | Select-Object -First 1
if (-not $route) { throw 'No default route: this PC is not on a network.' }
$ifIndex = $route.InterfaceIndex; $gateway = $route.NextHop
$me = Get-NetIPAddress -InterfaceIndex $ifIndex -AddressFamily IPv4 | Where-Object { $_.PrefixOrigin -ne 'WellKnown' } | Select-Object -First 1
$ifName = (Get-NetAdapter -InterfaceIndex $ifIndex -ErrorAction SilentlyContinue).Name
$base = ($me.IPAddress -split '\.')[0..2] -join '.'
Say "This PC: $($me.IPAddress)/$($me.PrefixLength) on '$ifName', router $gateway. Surveying $base.1-254 (read-only)."

# ---- 1. who answers ------------------------------------------------------------------------------------
$pings = @{}
foreach ($i in 1..254) { $ip = "$base.$i"; $pings[$ip] = (New-Object System.Net.NetworkInformation.Ping).SendPingAsync($ip, 800) }
try { [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($pings.Values), 5000) | Out-Null } catch { }
Start-Sleep -Milliseconds 500                                  # let the neighbor table catch up with the replies
$dev = @{}
function Get-Dev([string]$ip) { if (-not $dev.ContainsKey($ip)) { $dev[$ip] = [ordered]@{ ip = $ip; mac = ''; maker = ''; name = ''; ping = $false; ports = @(); web = ''; upnp = $null; seen = @() } }; $dev[$ip] }
foreach ($ip in $pings.Keys) {
    $t = $pings[$ip]
    if ($t.Status -eq 'RanToCompletion' -and $t.Result.Status -eq 'Success') { $d = Get-Dev $ip; $d.ping = $true; $d.seen += 'ping' }
}
foreach ($n in Get-NetNeighbor -InterfaceIndex $ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue) {
    if ($n.IPAddress -notlike "$base.*" -or $n.State -in 'Unreachable', 'Incomplete') { continue }
    if ($n.LinkLayerAddress -match '^(00-){5}00$|^FF-FF') { continue }
    $d = Get-Dev $n.IPAddress; $d.mac = $n.LinkLayerAddress; $d.seen += 'neighbor table'
}
$self = Get-Dev $me.IPAddress; $self.name = "$env:COMPUTERNAME (this PC)"
$self.mac = (Get-NetAdapter -InterfaceIndex $ifIndex -ErrorAction SilentlyContinue).MacAddress
Say "  $($dev.Count) devices answered."

# ---- 2. devices that describe themselves (SSDP / UPnP) ------------------------------------------------
$ssdp = @{}
try {
    $udp = New-Object System.Net.Sockets.UdpClient(0)
    $udp.Client.ReceiveTimeout = 400
    $msg = [Text.Encoding]::ASCII.GetBytes("M-SEARCH * HTTP/1.1`r`nHOST: 239.255.255.250:1900`r`nMAN: `"ssdp:discover`"`r`nMX: 2`r`nST: ssdp:all`r`n`r`n")
    $ep = New-Object System.Net.IPEndPoint([Net.IPAddress]::Parse('239.255.255.250'), 1900)
    1..2 | ForEach-Object { [void]$udp.Send($msg, $msg.Length, $ep); Start-Sleep -Milliseconds 200 }
    $until = (Get-Date).AddSeconds(3)
    while ((Get-Date) -lt $until) {
        try {
            $from = New-Object System.Net.IPEndPoint([Net.IPAddress]::Any, 0)
            $txt = [Text.Encoding]::ASCII.GetString($udp.Receive([ref]$from))
            $loc = [regex]::Match($txt, '(?im)^LOCATION:\s*(\S+)').Groups[1].Value
            $ip = $from.Address.ToString()
            if ($loc -and -not $ssdp.ContainsKey($loc)) { $ssdp[$loc] = $ip }
        } catch { }
    }
    $udp.Close()
} catch { Say "  (SSDP: $($_.Exception.Message))" }
foreach ($loc in $ssdp.Keys) {
    $ip = $ssdp[$loc]
    if ($ip -notlike "$base.*") { continue }
    try {
        $x = [xml](Invoke-WebRequest $loc -UseBasicParsing -TimeoutSec 3).Content
        $n = $x.root.device
        $d = Get-Dev $ip
        if (-not $d.upnp -or $n.modelName) {
            $d.upnp = [ordered]@{ name = [string]$n.friendlyName; maker = [string]$n.manufacturer; model = [string]$n.modelName
                                  number = [string]$n.modelNumber; type = ([string]$n.deviceType -replace '^urn:[^:]+:device:', '') }
        }
        if ('upnp' -notin $d.seen) { $d.seen += 'upnp' }
    } catch { }
}

# ---- 3. names: reverse DNS (1 s each, in parallel) ----------------------------------------------------
$dns = @{}
foreach ($ip in @($dev.Keys)) { $dns[$ip] = [Net.Dns]::GetHostEntryAsync($ip) }
try { [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($dns.Values), 3000) | Out-Null } catch { }
foreach ($ip in $dns.Keys) {
    $t = $dns[$ip]
    if ($t.Status -eq 'RanToCompletion' -and $t.Result.HostName -and $t.Result.HostName -ne $ip -and -not $dev[$ip].name) { $dev[$ip].name = $t.Result.HostName }
}

# ---- 4. makers from MAC addresses (IEEE's public list, cached) -----------------------------------------
$oui = Join-Path $Cache 'oui.csv'
if (-not (Test-Path $oui) -or ((Get-Date) - (Get-Item $oui).LastWriteTime).TotalDays -gt 90) {
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12   # PS 5.1 defaults to old TLS
        Invoke-WebRequest 'https://standards-oui.ieee.org/oui/oui.csv' -OutFile "$oui.tmp" -UseBasicParsing -TimeoutSec 90 -UserAgent 'Mozilla/5.0 (OCC network-survey)'
        Move-Item -Force "$oui.tmp" $oui
    } catch { Say "  (maker list not downloaded: $($_.Exception.Message))"; Remove-Item "$oui.tmp" -ErrorAction SilentlyContinue }
}
$makers = @{}
if (Test-Path $oui) { foreach ($r in Import-Csv $oui) { $makers[[string]$r.Assignment] = [string]$r.'Organization Name' } }
foreach ($d in $dev.Values) {
    if (-not $d.mac) { continue }
    $key = ($d.mac -replace '[-:]', '').ToUpper()
    if ($key.Length -ge 6) {
        $d.maker = [string]$makers[$key.Substring(0, 6)]
        # second hex digit 2/6/A/E = a "private" (randomized) address: phones and laptops hiding their real one
        if (-not $d.maker -and '26AE'.IndexOf($key[1]) -ge 0) { $d.maker = '(private / randomized MAC)' }
    }
}

# ---- 5. a few common ports (connect only) and web page titles ---------------------------------------------
$ports = 21, 22, 23, 53, 80, 139, 443, 445, 554, 631, 1883, 3389, 5000, 8080, 8443, 9100
$tries = New-Object System.Collections.Generic.List[object]
foreach ($ip in @($dev.Keys)) {
    if ($ip -eq $me.IPAddress) { continue }
    foreach ($p in $ports) { $c = New-Object System.Net.Sockets.TcpClient; $tries.Add(@{ ip = $ip; port = $p; c = $c; t = $c.ConnectAsync($ip, $p) }) }
}
try { [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($tries | ForEach-Object { $_.t }), $PortTimeoutMs * 4) | Out-Null } catch { }
foreach ($x in $tries) {
    if ($x.t.Status -eq 'RanToCompletion' -and $x.c.Connected) { $dev[$x.ip].ports += $x.port }
    try { $x.c.Close() } catch { }
}
[Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }   # home devices use self-signed certificates
foreach ($d in $dev.Values) {
    foreach ($p in 80, 8080, 443, 8443, 5000) {
        if ($p -notin $d.ports) { continue }
        $u = "$(if ($p -in 443, 8443) { 'https' } else { 'http' })://$($d.ip):$p/"
        try {
            $r = Invoke-WebRequest $u -UseBasicParsing -TimeoutSec 3 -MaximumRedirection 2
            $title = [regex]::Match($r.Content, '(?is)<title[^>]*>(.*?)</title>').Groups[1].Value.Trim() -replace '\s+', ' '
            $server = [string]$r.Headers['Server']
            $d.web = (@($title, $(if ($server) { "server: $server" })) | Where-Object { $_ }) -join ' | '
            if ($d.web) { break }
        } catch { }
    }
}
[Net.ServicePointManager]::ServerCertificateValidationCallback = $null

# ---- report -------------------------------------------------------------------------------------------
$list = @($dev.Values | Sort-Object { [int](($_.ip -split '\.')[3]) })
$out = [ordered]@{ when = (Get-Date).ToString('s'); pc = $me.IPAddress; prefix = $me.PrefixLength; gateway = $gateway; interface = $ifName; devices = $list }
[IO.File]::WriteAllText((Join-Path $Logs 'network-survey.json'), ($out | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
$lines = @("Network survey $((Get-Date).ToString('yyyy-MM-dd HH:mm')) - $base.0/24 from $($me.IPAddress), router $gateway - $($list.Count) devices", '')
foreach ($d in $list) {
    $what = @()
    if ($d.ip -eq $gateway) { $what += 'ROUTER' }
    if ($d.upnp) { $what += (@($d.upnp.maker, $d.upnp.model, $d.upnp.number) | Where-Object { $_ }) -join ' ' ; if ($d.upnp.name) { $what += "'$($d.upnp.name)'" } }
    $label = (@($d.name, $d.maker) | Where-Object { $_ }) -join ' | '
    $lines += ('{0,-15} {1,-17} {2}' -f $d.ip, $d.mac, $label)
    if ($what) { $lines += "                  is: $($what -join ', ')" }
    if ($d.ports) { $lines += "                  open: $(($d.ports | Sort-Object) -join ', ')" }
    if ($d.web) { $lines += "                  web: $($d.web)" }
}
$shared = @($list | Where-Object { $_.mac -and $_.ip -ne $me.IPAddress } | Group-Object { $_.mac } | Where-Object { $_.Count -ge 3 })
foreach ($g in $shared) {
    $lines += '', "NOTE: $($g.Count) addresses answer with the same MAC $($g.Name) ($(@($g.Group)[0].maker))." ,
              '      This PC reaches them through a bridge that hides their real MACs (wireless bridge / MAC-NAT / proxy ARP),',
              '      so makers can only be read from ports, web pages and UPnP. Run from a wired port on the router to see real MACs.'
}
$lines += '', "Took $([math]::Round(((Get-Date) - $t0).TotalSeconds)) s. Nothing was changed on any device."
[IO.File]::WriteAllLines((Join-Path $Logs 'network-survey.txt'), $lines)
$lines | ForEach-Object { Say $_ }
