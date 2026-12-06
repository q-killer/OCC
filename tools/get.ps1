<#
  get.ps1 - install small command-line tools when they're needed, from existing package libraries. No admin.
    tools\get.bat                       list the catalog and what's installed
    tools\get.bat rg jq duckdb          install those (any Scoop app name works too, e.g. tools\get.bat ffmpeg,
                                        or from another Scoop library: tools\get.bat extras/libreoffice)
    tools\get.bat -All                  install the whole catalog (tools\catalog.json)
    tools\get.bat -Remove jq            uninstall
    tools\get.bat -Router 192.168.1.1 tcpdump     on a router/NAS over SSH: finds apk (OpenWrt 25.12+) or opkg
                                                  (older OpenWrt, Entware), shows the command, runs it when you say so

  Windows uses Scoop (scoop.sh): apps go in %USERPROFILE%\scoop, per user, no admin, no UAC; manifests pin versions and
  checksums, and "scoop uninstall" removes cleanly. Scoop itself is set up the first time a tool is asked for.
  After each install the tool is run once (--version) so a block by Smart App Control or antivirus shows up at once.
  Log: logs\get.txt
#>
param(
    [Parameter(Position = 0, ValueFromRemainingArguments)][string[]]$Names,
    [switch]$All, [switch]$Remove,
    [string]$Router, [string]$User = 'root'
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$Kit = Split-Path $PSScriptRoot -Parent
$Logs = Join-Path $Kit 'logs'; New-Item -ItemType Directory -Force $Logs | Out-Null
$LogFile = Join-Path $Logs 'get.txt'
function Say([string]$m, [string]$c = 'Gray') { Write-Host $m -ForegroundColor $c; Add-Content $LogFile $m }
$cat = Get-Content (Join-Path $PSScriptRoot 'catalog.json') -Raw | ConvertFrom-Json
$Names = @($Names | ForEach-Object { $_ -split '[,\s]+' } | Where-Object { $_ })

# ---- router / NAS over SSH ----------------------------------------------------------------------------
if ($Router) {
    if (-not (Get-Command ssh -ErrorAction SilentlyContinue)) { throw 'ssh not found (Windows OpenSSH Client: Settings > System > Optional features).' }
    if (-not $Names) { $Names = @() }
    Say "Asking $User@$Router which package manager it has (you type the password if it asks)..." 'Cyan'
    $pm = (& ssh -o ConnectTimeout=8 "$User@$Router" 'if command -v apk >/dev/null; then echo apk; elif command -v opkg >/dev/null; then echo opkg; elif [ -x /opt/bin/opkg ]; then echo /opt/bin/opkg; else echo none; fi' 2>$null | Select-Object -Last 1)
    if (-not $pm -or $pm -eq 'none') { throw "$Router has neither apk nor opkg. On stock firmware, Entware (entware.net) adds opkg under /opt if the router has USB storage." }
    $kind = if ($pm -eq 'apk') { 'apk' } else { 'opkg' }
    $c = $cat.router.$kind
    $pkgs = if ($Names) { $Names -join ' ' } else { '' }
    $cmd = if (-not $pkgs) { $c.list } elseif ($Remove) { $c.remove -replace '\{pkg\}', $pkgs } else { "$($c.update) && $($c.install -replace '\{pkg\}', $pkgs)" }
    if ($pm -like '/opt/*') { $cmd = $cmd -replace '\bopkg\b', '/opt/bin/opkg' }
    Say "$Router uses $kind. Command: $cmd"
    if ($pkgs) {
        $ok = Read-Host "Run it on $Router now? (y/N)"
        if ($ok -notmatch '^y') { Say 'Not run.'; return }
    }
    & ssh "$User@$Router" $cmd
    Say "exit code $LASTEXITCODE"
    return
}

# ---- Windows: Scoop --------------------------------------------------------------------------------------
$ScoopDir = if ($env:SCOOP) { $env:SCOOP } else { Join-Path $env:USERPROFILE 'scoop' }
$Shims = Join-Path $ScoopDir 'shims'
function Get-Scoop {
    $s = Join-Path $Shims 'scoop.ps1'
    if (Test-Path $s) { return $s }
    Say 'Setting up Scoop (scoop.sh) in your user folder, no admin...' 'Cyan'
    $inst = Join-Path $env:TEMP 'occ-scoop-install.ps1'
    # Scoop's official installer (github.com/ScoopInstaller/Install, served by get.scoop.sh). Saved to a file, its
    # SHA-256 logged, then run as a file with -File (not piped into Invoke-Expression), as this user, without admin.
    Invoke-WebRequest 'https://get.scoop.sh' -OutFile $inst -UseBasicParsing -TimeoutSec 120
    Say "  installer sha256 $((Get-FileHash $inst -Algorithm SHA256).Hash)"
    & powershell -NoProfile -ExecutionPolicy Bypass -File $inst 2>&1 | ForEach-Object { Say "  $_" }
    Remove-Item $inst -Force -ErrorAction SilentlyContinue
    if (-not (Test-Path $s)) { throw 'Scoop did not install (see above).' }
    $s
}
function Invoke-Scoop([string[]]$a) {
    $s = Get-Scoop
    & powershell -NoProfile -ExecutionPolicy Bypass -File $s @a 2>&1 | ForEach-Object { Say ("  $_" -replace '\e\[[0-9;]*m', '') }
}
function Test-Tool([string]$exe) {
    # run it once: proves Windows (Smart App Control, antivirus) lets it run. The real exe, then the shim.
    $paths = @()
    $real = Get-ChildItem (Join-Path $ScoopDir 'apps\*\current') -Filter "$exe.exe" -Recurse -Depth 2 -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($real) { $paths += $real.FullName }
    if (Test-Path (Join-Path $Shims "$exe.exe")) { $paths += (Join-Path $Shims "$exe.exe") }
    $res = @()
    foreach ($p in $paths) {
        try {
            $psi = New-Object Diagnostics.ProcessStartInfo $p, $(if ($exe -eq '7z') { '' } else { '--version' })   # 7z prints its banner with no arguments
            $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
            $pr = [Diagnostics.Process]::Start($psi)
            $o = $pr.StandardOutput.ReadToEnd() + $pr.StandardError.ReadToEnd()
            [void]$pr.WaitForExit(15000)
            $first = (($o -split "`n") | Where-Object { $_.Trim() } | Select-Object -First 1)
            $res += "$(if ($p -like "$Shims*") { 'shim' } else { 'exe' }) ok: $($first.Trim())"
        } catch { $res += "$(if ($p -like "$Shims*") { 'shim' } else { 'exe' }) BLOCKED: $($_.Exception.Message)" }
    }
    if (-not $res) { 'not found' } else { $res -join ' | ' }
}

$installed = @{}
if (Test-Path (Join-Path $ScoopDir 'apps')) { Get-ChildItem (Join-Path $ScoopDir 'apps') -Directory | ForEach-Object { $installed[$_.Name] = $true } }

if (-not $Names -and -not $All) {
    Write-Host "Tools OCC can install on demand (tools\get.bat NAME ...):" -ForegroundColor Cyan
    foreach ($t in $cat.windows) { Write-Host ('  {0,-3} {1,-8} {2}' -f $(if ($installed[$t.app]) { '[x]' } else { '[ ]' }), $t.name, $t.use) }
    Write-Host "Any other Scoop app works too (scoop.sh lists thousands). Routers: tools\get.bat -Router <ip> <package>"
    return
}

if ($All) { $Names = @($cat.windows | ForEach-Object { $_.name }) }
$apps = foreach ($n in $Names) { $t = $cat.windows | Where-Object { $_.name -eq $n -or $_.app -eq $n } | Select-Object -First 1; if ($t) { $t } else { [pscustomobject]@{ name = $n; app = $n } } }
Say "== $(if ($Remove) { 'Remove' } else { 'Install' }) $((Get-Date).ToString('yyyy-MM-dd HH:mm')): $(($apps | ForEach-Object { $_.app }) -join ', ')"

if ($Remove) { Invoke-Scoop (@('uninstall') + @($apps | ForEach-Object { $_.app })); return }

$todo = @($apps | Where-Object { -not $installed[($_.app -split '/')[-1]] } | ForEach-Object { $_.app })
# apps from another Scoop library ("bucket"), e.g. extras/libreoffice: add that library first (it uses git)
foreach ($b in @($todo | Where-Object { $_ -match '/' } | ForEach-Object { ($_ -split '/')[0] } | Sort-Object -Unique)) {
    if (-not (Test-Path (Join-Path $ScoopDir "buckets\$b"))) { Say "Adding Scoop's '$b' library" 'Cyan'; Invoke-Scoop @('bucket', 'add', $b) }
}
if ($todo) { Invoke-Scoop (@('install') + $todo) } else { Say '  already installed' }
Say 'Check that each one runs:'
foreach ($t in $apps) { Say ('  {0,-8} {1}' -f $t.name, (Test-Tool $t.name)) }
if (($env:PATH -split ';') -notcontains $Shims) { Say "New windows will find them on PATH; this one: `$env:PATH = '$Shims;' + `$env:PATH" 'DarkGray' }
