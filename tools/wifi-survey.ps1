<#
  wifi-survey.ps1 - nearby Wi-Fi networks, their signal, channel and security, and which channel is least crowded.
  Read-only, no admin: it only reads Windows' own scan list (netsh wlan). Nothing connects, nothing is changed.
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\wifi-survey.ps1        (or double-click wifi-survey.bat)
  Report: logs\wifi-survey.txt and .json.
  Windows 11 24H2 and later only show the list when location is allowed for desktop apps
  (Settings > Privacy & security > Location); the report says so when that is what's missing.
#>
$ErrorActionPreference = 'Continue'
$Kit = Split-Path $PSScriptRoot -Parent
$Logs = Join-Path $Kit 'logs'; New-Item -ItemType Directory -Force $Logs | Out-Null
function Done([string[]]$lines) { [IO.File]::WriteAllLines((Join-Path $Logs 'wifi-survey.txt'), $lines); $lines | ForEach-Object { Write-Host $_ }; exit }

$ifs = (& netsh wlan show interfaces) -join "`n"
if ($ifs -match 'There is no wireless interface|wlansvc.*not running|is not running') {
    Done @("Wi-Fi survey $((Get-Date).ToString('yyyy-MM-dd HH:mm')): this PC has no Wi-Fi adapter (or the WLAN service is off). Nothing to scan.")
}
$myBssid = [regex]::Match($ifs, '(?m)^\s*(AP )?BSSID\s*:\s*([0-9a-f:]{17})').Groups[2].Value
$raw = (& netsh wlan show networks mode=bssid) -join "`n"
if ($raw -match 'location' -and $raw -notmatch 'BSSID') {
    Done @("Wi-Fi survey: Windows hid the network list because location access is off for desktop apps.",
           "Turn on Settings > Privacy & security > Location > 'Let desktop apps access your location', then run this again.")
}

# ---- parse netsh's list (English Windows) ----------------------------------------------------------------
$aps = New-Object System.Collections.Generic.List[object]
$ssid = ''; $auth = ''; $enc = ''; $cur = $null
foreach ($line in $raw -split "`n") {
    $t = $line.Trim()
    if ($t -match '^SSID \d+ : ?(.*)$') { $ssid = $Matches[1]; if (-not $ssid) { $ssid = '(hidden)' }; continue }
    if ($t -match '^Authentication\s*: (.*)$') { $auth = $Matches[1]; continue }
    if ($t -match '^Encryption\s*: (.*)$') { $enc = $Matches[1]; continue }
    if ($t -match '^BSSID \d+\s*: ([0-9a-f:]{17})') {
        $cur = [pscustomobject]@{ ssid = $ssid; bssid = $Matches[1]; signal = 0; dbm = 0; radio = ''; band = ''; channel = 0; auth = $auth; enc = $enc; mine = $false }
        $aps.Add($cur); continue
    }
    if (-not $cur) { continue }
    if ($t -match '^Signal\s*: (\d+)%') { $cur.signal = [int]$Matches[1]; $cur.dbm = [int]($cur.signal / 2 - 100) }
    elseif ($t -match '^Radio type\s*: (.*)$') { $cur.radio = $Matches[1] }
    elseif ($t -match '^Band\s*: (.*)$') { $cur.band = $Matches[1] }
    elseif ($t -match '^Channel\s*: (\d+)') { $cur.channel = [int]$Matches[1] }
}
foreach ($a in $aps) {
    if (-not $a.band) { $a.band = if ($a.channel -le 14) { '2.4 GHz' } else { '5 GHz' } }     # older Windows has no Band line (no 6 GHz there either)
    if ($myBssid -and $a.bssid -eq $myBssid) { $a.mine = $true }
}
if (-not $aps.Count) { Done @("Wi-Fi survey $((Get-Date).ToString('yyyy-MM-dd HH:mm')): no networks in Windows' scan list.") }

# ---- crowding: 2.4 GHz channels overlap +-4, so count everything near 1, 6 and 11 (weighted by signal) -----------------
$best24 = $null; $load = [ordered]@{}
foreach ($ch in 1, 6, 11) {
    $load["$ch"] = [math]::Round((($aps | Where-Object { $_.band -like '2.4*' -and [math]::Abs($_.channel - $ch) -le 4 } | ForEach-Object { $_.signal / 100.0 }) | Measure-Object -Sum).Sum, 1)
}
$best24 = ($load.GetEnumerator() | Sort-Object Value | Select-Object -First 1).Key
$by5 = $aps | Where-Object { $_.band -notlike '2.4*' } | Group-Object channel | Sort-Object { [int]$_.Name }

$sorted = @($aps | Sort-Object @{ e = 'band' }, @{ e = 'signal'; Descending = $true })
$out = [ordered]@{ when = (Get-Date).ToString('s'); pc = $env:COMPUTERNAME; connectedTo = $myBssid; load24 = $load; best24 = $best24; networks = $sorted }
[IO.File]::WriteAllText((Join-Path $Logs 'wifi-survey.json'), ($out | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding($false)))

$L = @("Wi-Fi survey $((Get-Date).ToString('yyyy-MM-dd HH:mm')) from $env:COMPUTERNAME - $($aps.Count) access points, $(@($aps | Select-Object -ExpandProperty ssid -Unique).Count) networks", '',
       ('{0,-1} {1,-28} {2,-17} {3,7} {4,7} {5,-8} {6,-4} {7}' -f '', 'Network', 'BSSID', 'Signal', 'dBm~', 'Band', 'Ch', 'Security'))
foreach ($a in $sorted) {
    $sec = "$($a.auth) $($a.enc)".Trim()
    $flag = if ($a.auth -match '^Open' -or $a.enc -match 'WEP|None') { '  << OPEN/WEAK' } elseif ($a.auth -match 'WPA-Personal|WPA-Enterprise$' -or $a.enc -match 'TKIP') { '  << old WPA/TKIP' } else { '' }
    $L += ('{0,-1} {1,-28} {2,-17} {3,6}% {4,7} {5,-8} {6,-4} {7}{8}' -f $(if ($a.mine) { '*' } else { '' }), ($a.ssid.Substring(0, [math]::Min(28, $a.ssid.Length))), $a.bssid, $a.signal, $a.dbm, $a.band, $a.channel, $sec, $flag)
}
$L += '', "2.4 GHz crowding (sum of nearby signal, lower is better): ch 1 = $($load['1']), ch 6 = $($load['6']), ch 11 = $($load['11'])  -> least crowded: $best24"
if ($by5) { $L += "5/6 GHz access points per channel: $(($by5 | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ', ')" }
$L += '* = the access point this PC is connected to. dBm is estimated from Windows'' signal %.', 'Read-only: nothing was connected or changed.'
Done $L
