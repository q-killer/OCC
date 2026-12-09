<#
  qbt-qos.ps1 - keep qBittorrent from starving everything else on the connection. No admin.
    & "$env:OCC_KIT\tools\qbt-qos.ps1"                      measure the line, then cap qBittorrent below it
    ... -UpPercent 70 -DownPercent 80                       how much of the measured speed qBittorrent may use (defaults)
    ... -UpKiB 2000 -DownKiB 20000                          set the caps yourself (KiB/s) instead of measuring
    ... -Show                                               print the current limits and the last measurement, change nothing
    ... -Off                                                remove the caps (back to unlimited)
  Why upload matters most: when a torrent fills the upload, the acknowledgements every other download needs queue behind
  it, and browsers, updates and installers stall at 0 bytes even though the download side looks free.
  What it sets in %APPDATA%\qBittorrent\qBittorrent.ini, [BitTorrent]: global upload and download limits, counts
  protocol overhead and uTP inside the limits, leaves LAN traffic unlimited, and trims connection counts to sane numbers.
  qBittorrent rewrites its settings when it exits, so the file is only edited while qBittorrent is closed; it is
  closed for the edit and started again if it was running (its torrents resume where they were). A copy of the old
  settings is kept as qBittorrent.ini.before-qos. Measurements and changes are logged to logs\qbt-qos.txt.
#>
param(
    [ValidateRange(10, 95)][int]$UpPercent = 70,
    [ValidateRange(10, 100)][int]$DownPercent = 80,
    [int]$UpKiB,
    [int]$DownKiB,
    [switch]$Show,
    [switch]$Off
)
$ErrorActionPreference = 'Stop'
$Kit = Split-Path $PSScriptRoot -Parent
$LogFile = Join-Path $Kit 'logs\qbt-qos.txt'; New-Item -ItemType Directory -Force (Split-Path $LogFile) | Out-Null
function Say([string]$m) { Write-Host $m; Add-Content $LogFile "$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))  $m" }
$Ini = Join-Path $env:APPDATA 'qBittorrent\qBittorrent.ini'
if (-not (Test-Path -LiteralPath $Ini)) { throw "No qBittorrent settings at $Ini. Start qBittorrent once, close it, then run this again." }

$Keys = [ordered]@{}            # [BitTorrent] Session\<name> = value
function Get-Setting([string]$name) {
    $m = Select-String -LiteralPath $Ini -Pattern ('^Session\\' + [regex]::Escape($name) + '=(.*)$') | Select-Object -First 1
    if ($m) { $m.Matches[0].Groups[1].Value } else { '(default)' }
}
function Show-Limits {
    foreach ($n in 'GlobalUPSpeedLimit', 'GlobalDLSpeedLimit', 'IncludeOverheadInLimits', 'uTPRateLimited', 'IgnoreLimitsOnLAN', 'MaxConnections', 'MaxUploads', 'MaxConnectionsPerTorrent', 'MaxUploadsPerTorrent') {
        $v = Get-Setting $n
        if ($n -like 'Global*' -and $v -match '^\d+$') { $v = if ([int]$v -eq 0) { 'unlimited' } else { "$v KiB/s ($([math]::Round([int]$v * 8 / 1024, 1)) Mbit/s)" } }
        '  {0,-26} {1}' -f $n, $v
    }
    $last = if (Test-Path $LogFile) { Select-String -LiteralPath $LogFile -Pattern 'measured:' | Select-Object -Last 1 }
    if ($last) { '  last ' + $last.Line.Trim() }
}
if ($Show) { "qBittorrent limits in $Ini"; Show-Limits; return }

# ---- measure the line (only meaningful while qBittorrent is not moving data) ---------------------------------------
$curl = Join-Path $env:SystemRoot 'System32\curl.exe'
function Measure-Line {
    $down = & $curl -sS -o NUL --max-time 20 -w '%{speed_download}' 'https://speed.cloudflare.com/__down?bytes=25000000' 2>$null
    $tmp = Join-Path $env:TEMP 'occ-qos-up.bin'
    $buf = New-Object byte[] (8MB); (New-Object Random).NextBytes($buf); [IO.File]::WriteAllBytes($tmp, $buf)
    $up = & $curl -sS -o NUL --max-time 20 -w '%{speed_upload}' --data-binary "@$tmp" 'https://speed.cloudflare.com/__up' 2>$null
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    [pscustomobject]@{ DownKiB = [int]([double]$down / 1024); UpKiB = [int]([double]$up / 1024) }
}

# ---- close qBittorrent for the edit ------------------------------------------------------------------------------
$proc = Get-Process qbittorrent -ErrorAction SilentlyContinue | Select-Object -First 1
$exe = if ($proc) { $proc.Path } else { Join-Path $env:ProgramFiles 'qBittorrent\qbittorrent.exe' }
if ($proc) {
    Say 'Closing qBittorrent so its settings can be edited (it saves them on exit) ...'
    & taskkill /im qbittorrent.exe | Out-Null
    for ($i = 0; $i -lt 30 -and (Get-Process qbittorrent -ErrorAction SilentlyContinue); $i++) { Start-Sleep 1 }
    if (Get-Process qbittorrent -ErrorAction SilentlyContinue) { Stop-Process -Name qbittorrent -Force; Start-Sleep 2 }
}

try {
    if ($Off) {
        $Keys['GlobalUPSpeedLimit'] = 0; $Keys['GlobalDLSpeedLimit'] = 0
        Say 'Removing the qBittorrent speed caps.'
    } else {
        if (-not $UpKiB -or -not $DownKiB) {
            Say 'Measuring the connection (about 30 s) ...'
            $m = Measure-Line
            Say "  measured: down $($m.DownKiB) KiB/s ($([math]::Round($m.DownKiB * 8 / 1024, 1)) Mbit/s), up $($m.UpKiB) KiB/s ($([math]::Round($m.UpKiB * 8 / 1024, 1)) Mbit/s)"
            if ($m.DownKiB -lt 64 -or $m.UpKiB -lt 16) { throw 'The measurement looks wrong (the line may be busy, or the test site unreachable). Close whatever is downloading and run again, or give -UpKiB and -DownKiB.' }
            if (-not $UpKiB) { $UpKiB = [int]($m.UpKiB * $UpPercent / 100) }
            if (-not $DownKiB) { $DownKiB = [int]($m.DownKiB * $DownPercent / 100) }
        }
        $Keys['GlobalUPSpeedLimit'] = $UpKiB; $Keys['GlobalDLSpeedLimit'] = $DownKiB
        $Keys['IncludeOverheadInLimits'] = 'true'; $Keys['uTPRateLimited'] = 'true'; $Keys['IgnoreLimitsOnLAN'] = 'true'
        $Keys['MaxConnections'] = 200; $Keys['MaxConnectionsPerTorrent'] = 60; $Keys['MaxUploads'] = 20; $Keys['MaxUploadsPerTorrent'] = 6
        Say "Capping qBittorrent: upload $UpKiB KiB/s, download $DownKiB KiB/s, overhead counted, LAN unlimited."
    }

    $bak = "$Ini.before-qos"
    if (-not (Test-Path -LiteralPath $bak)) { Copy-Item -LiteralPath $Ini $bak }
    $lines = [Collections.Generic.List[string]]([IO.File]::ReadAllLines($Ini))
    $sec = $lines.IndexOf('[BitTorrent]')
    if ($sec -lt 0) { $lines.Add(''); $lines.Add('[BitTorrent]'); $sec = $lines.Count - 1 }
    foreach ($k in $Keys.Keys) {
        $line = "Session\$k=$($Keys[$k])"; $done = $false
        for ($i = $sec + 1; $i -lt $lines.Count -and $lines[$i] -notmatch '^\['; $i++) {
            if ($lines[$i] -like "Session\$k=*") { $lines[$i] = $line; $done = $true; break }
        }
        if (-not $done) { $lines.Insert($sec + 1, $line) }
    }
    [IO.File]::WriteAllLines($Ini, $lines, (New-Object Text.UTF8Encoding $false))
    "Now in $Ini"; Show-Limits
} finally {
    if ($proc -and (Test-Path -LiteralPath $exe)) { Start-Process $exe; Say 'qBittorrent started again; its torrents resume where they were.' }
}
