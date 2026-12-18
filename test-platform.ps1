<#
  test-platform.ps1 - check the kit works on THIS computer, top to bottom. Read-only apart from logs/ui.
    Windows:     powershell -ExecutionPolicy Bypass -File test-platform.ps1
    Mac/Linux:   pwsh test-platform.ps1   (or the kit's own: bin/<system>/pwsh/<version>/pwsh test-platform.ps1)
#>
param([int]$TimeoutSec = 60)
$ErrorActionPreference = 'Stop'
$Kit = $PSScriptRoot
. (Join-Path $Kit 'openadapt/llm.ps1')
$fails = 0
function Say($name, $ok, $detail, [switch]$Warn) {
    $tag = if ($ok) { 'PASS' } elseif ($Warn) { 'WARN' } else { $script:fails++; 'FAIL' }
    $c = @{ PASS = 'Green'; WARN = 'Yellow'; FAIL = 'Red' }[$tag]
    Write-Host ("  {0,-26} {1,-5} {2}" -f $name, $tag, $detail) -ForegroundColor $c
}
$p = Get-KitPlatform
Write-Host "== this computer"
Say 'system' $true "$($p.Key)  (PowerShell $($PSVersionTable.PSVersion) $($PSVersionTable.PSEdition))"
Say 'memory' $true "$(Get-RamGB)GB RAM, $(Get-VramGB)GB usable by the GPU"
Say 'graphics' $true (Get-GpuSummary)
$admin = if ($p.IsWindows) { ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } else { (& id -u) -eq '0' }
Say 'running as normal user' (-not $admin) $(if ($admin) { 'running elevated - the kit never needs this; test as a normal user' } else { 'no admin/root' }) -Warn

Write-Host "== programs for $($p.Key)  ($(Get-KitBinDir))"
foreach ($n in 'ollama', 'pwsh') {
    if ($n -eq 'pwsh' -and $p.IsWindows) { continue }
    $e = Find-KitExe $n
    $own = $e -and $e.StartsWith((Join-Path $Kit 'bin'))
    Say $n ([bool]$e) $(if ($e) { "$(if ($own) { 'kit copy' } else { 'installed on this computer' }): $e" } else { "missing - run setup-platform.ps1 -Targets $($p.Key)" }) -Warn
}
$py = Get-KitPython
Say 'teaching engine (OpenAdapt)' ([bool]$py) $(if ($py) { $py } else { 'not installed for this system (setup-platform.ps1 -OpenAdapt, or setup-openadapt.ps1 on Windows); everything else works' }) -Warn
$cdOk = Test-Path (Join-Path $Kit 'tools/changedetection/site-packages/changedetectionio')
Say 'page watching' $cdOk $(if ($cdOk) { 'changedetection.io, batch mode (no server)' } else { 'not installed (tools/changedetection/setup-changedetection.ps1); a simple built-in check is used' }) -Warn

Write-Host "== messages"
. (Join-Path $Kit 'openadapt/watch-sources.ps1')
. (Join-Path $Kit 'openadapt/notify.ps1')
$nodeExe = Get-KitNode
Say 'Node.js (Microsoft 365)' ([bool]$nodeExe) $(if ($nodeExe) { $nodeExe } else { "missing - setup-platform.ps1 -Only node" }) -Warn
$ms = Get-Ms365Entry
Say 'Microsoft 365 connector' ([bool]$ms) $(if ($ms) { "ms-365-mcp-server $($ms.Version)" } else { 'not installed (tools/ms365/setup-ms365.ps1); practice inbox and classic Outlook still work' }) -Warn
$nt = @(Get-NotifyTargets)
Say 'notices go to' ($nt -notcontains 'console' -or $nt.Count -gt 1) (($nt | ForEach-Object { $_ -replace '://.*$', '://...' }) -join ', ') -Warn
Say 'watcher settings' (Test-Path (Join-Path $Kit 'openadapt/watch.json')) $(if (Test-Path (Join-Path $Kit 'openadapt/watch.json')) { 'openadapt/watch.json' } else { 'none yet - made from watch.example.json the first time it starts' }) -Warn

Write-Host "== model"
$url = if ($env:OLLAMA_HOST -match '^https?://') { $env:OLLAMA_HOST } else { 'http://127.0.0.1:11434' }
$up = try { Invoke-RestMethod "$url/api/tags" -TimeoutSec 3 | Out-Null; $true } catch { $false }
Say 'model engine answering' $up $(if ($up) { $url } else { 'not running yet - the front door starts the kit copy itself' }) -Warn
if ($up) { Say 'best model that fits' $true (Select-Model -Role planner -Url $url) }

Write-Host "== front door (the page)"
$shell = Get-KitShell
$out = Join-Path ([IO.Path]::GetTempPath()) "fk-fd-$PID.out"
$port = Get-Random -Minimum 20000 -Maximum 40000
$sp = @{ FilePath = $shell; ArgumentList = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Kit 'openadapt/frontdoor.ps1')`" -NoBrowser -Port $port -IdleMinutes 2"
         PassThru = $true; RedirectStandardOutput = $out; RedirectStandardError = "$out.err" }
if ($p.IsWindows) { $sp.WindowStyle = 'Hidden' }
$fd = Start-Process @sp
$tok = $null
for ($i = 0; $i -lt $TimeoutSec * 4 -and -not $tok; $i++) {
    Start-Sleep -Milliseconds 250
    if (Test-Path $out) { $m = [regex]::Match("$(Get-Content $out -Raw -ErrorAction SilentlyContinue)", 't=([0-9a-f]{48})'); if ($m.Success) { $tok = $m.Groups[1].Value } }
    if ($fd.HasExited) { break }
}
Say 'page starts' ([bool]$tok) $(if ($tok) { "127.0.0.1:$port" } else { "didn't start: $((Get-Content "$out.err" -Raw -ErrorAction SilentlyContinue) -replace '\s+', ' ')" })
if ($tok) {
    $b = "http://127.0.0.1:$port"
    $h = @{ 'X-Kit-Token' = $tok }
    $code = { param($u, $hd) try { (Invoke-WebRequest $u -Headers $hd -UseBasicParsing -TimeoutSec 10).StatusCode } catch { [int]$_.Exception.Response.StatusCode } }
    Say 'refuses no token' ((& $code "$b/api/status" @{}) -eq 403) 'API without the token -> 403'
    Say 'refuses page w/o token' ((& $code "$b/" @{}) -eq 403) 'page without the token -> 403'
    $st = Invoke-RestMethod "$b/api/status" -Headers $h
    Say 'status' $true "system $($st.system), model $($st.model), engine $(if ($st.ollama) { 'up' } else { 'DOWN' })"
    $tasks = @(Invoke-RestMethod "$b/api/tasks" -Headers $h | ForEach-Object { $_ })
    Say 'tasks listed' ($tasks.Count -gt 0) "$($tasks.Count) tasks for this system"
    try {
        $lan = [System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName()) | Where-Object { $_.AddressFamily -eq 'InterNetwork' -and -not [System.Net.IPAddress]::IsLoopback($_) } | Select-Object -First 1
        if ($lan) {
            $c = New-Object System.Net.Sockets.TcpClient
            $r = $c.BeginConnect($lan, $port, $null, $null); $reach = $r.AsyncWaitHandle.WaitOne(1500) -and $c.Connected; $c.Close()
            Say 'not reachable from network' (-not $reach) "connecting via $lan -> $(if ($reach) { 'CONNECTED (should not happen)' } else { 'refused' })"
        }
    } catch { }
    try { Invoke-RestMethod "$b/api/quit" -Method Post -Headers $h -ContentType 'application/json' -Body '{}' | Out-Null } catch { }
}
Start-Sleep -Milliseconds 500
if (-not $fd.HasExited) { Stop-Process -Id $fd.Id -Force -ErrorAction SilentlyContinue }
Remove-Item $out, "$out.err" -ErrorAction SilentlyContinue
Write-Host $(if ($fails) { "`n$fails problem(s)." } else { "`nAll required checks passed." }) -ForegroundColor $(if ($fails) { 'Red' } else { 'Green' })
