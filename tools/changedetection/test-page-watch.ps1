<#
  test-page-watch.ps1 - check "Tell me when a web page changes" end to end, with no internet.
    powershell -ExecutionPolicy Bypass -File tools\changedetection\test-page-watch.ps1
  Serves a test page on 127.0.0.1 (this computer only, random port, closed at the end), changes it the way real
  pages change, and checks what the task says and which notices it sends. Runs both engines: changedetection.io
  (if installed) and the simple built-in check. State and notices go to a temporary folder, removed afterwards.
#>
$ErrorActionPreference = 'Stop'
$Kit = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$Task = Join-Path $Kit 'openadapt/skills/page-watch.ps1'
$Tmp = Join-Path ([IO.Path]::GetTempPath()) ("occ-pw-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force $Tmp | Out-Null
$Page = Join-Path $Tmp 'page.html'
$Notices = Join-Path $Tmp 'notices.jsonl'
function Set-Page([string]$Body) { [IO.File]::WriteAllText($Page, "<html><body><h1>Vendor status</h1>$Body</body></html>") }

# A tiny web server for the test page, in the background of this window.
$listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
$listener.Start()
$port = $listener.LocalEndpoint.Port
$ps = [powershell]::Create()
$null = $ps.AddScript({
    param($l, $file)
    while ($true) {
        $c = $l.AcceptTcpClient()
        try {
            $s = $c.GetStream(); $r = New-Object IO.StreamReader($s)
            while (($line = $r.ReadLine())) { }                          # read the request headers
            $body = [Text.Encoding]::UTF8.GetBytes([IO.File]::ReadAllText($file))
            $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: text/html; charset=utf-8`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
            $s.Write($head, 0, $head.Length); $s.Write($body, 0, $body.Length); $s.Flush()
        } catch { } finally { $c.Close() }
    }
}).AddArgument($listener).AddArgument($Page)
$null = $ps.BeginInvoke()

$script:pass = 0; $script:fail = 0
function Invoke-Task([hashtable]$A) {
    try { (& $Task @A -StateDir $Tmp -NotifyTo "file:$Notices" 6>&1 | Out-String) }
    catch { "ERROR: $($_.Exception.Message)" }
}
function Test-Case([string]$Name, [string]$Out, [string]$Expect, [int]$NoticesNow) {
    $n = if (Test-Path $Notices) { @(Get-Content $Notices).Count } else { 0 }
    $ok = ($Out -match $Expect) -and ($n -eq $NoticesNow)
    if ($ok) { $script:pass++; Write-Host "  PASS  $Name" -ForegroundColor Green }
    else { $script:fail++; Write-Host "  FAIL  $Name  (wanted /$Expect/ and $NoticesNow notice(s), got $n)" -ForegroundColor Red; Write-Host ($Out.Trim() -replace '(?m)^', '        ') -ForegroundColor DarkGray }
}

try {
    $cd = Test-Path (Join-Path $Kit 'tools/changedetection/site-packages/changedetectionio')
    $engines = @(@{ Name = 'built-in'; Args = @{ BuiltIn = $true } })
    if ($cd) { $engines = @(@{ Name = 'changedetection.io'; Args = @{ AllowPrivate = $true } }) + $engines }
    else { Write-Host 'changedetection.io is not installed (tools\changedetection\setup-changedetection.ps1); testing the built-in check only.' -ForegroundColor Yellow }
    $sent = 0
    foreach ($e in $engines) {
        Write-Host "`n$($e.Name)" -ForegroundColor Cyan
        $u = "http://127.0.0.1:$port/$($e.Name -replace '\W', '')"
        $a = $e.Args + @{ Url = $u }
        Set-Page '<p>All systems normal</p><p>Updated 5 minutes ago</p>'
        Test-Case 'first check saves the page' (Invoke-Task $a) 'First check' $sent
        Set-Page '<p>All systems normal</p><p>Updated 9 minutes ago, at 10:42 pm</p>'
        Test-Case 'only the clock changed: no notice' (Invoke-Task $a) 'No change' $sent
        Set-Page '<p>Major outage: email delivery</p><p>Updated 1 minutes ago</p>'
        $sent++
        Test-Case 'real change: notice with the new line' (Invoke-Task $a) '\+ Major outage: email delivery' $sent
        Test-Case 'checked again, nothing new: no notice' (Invoke-Task $a) 'No change' $sent

        $a = $e.Args + @{ Url = "$u-phrase"; Contains = 'maintenance' }
        Set-Page '<p>All systems normal</p>'
        Test-Case 'phrase: first check' (Invoke-Task $a) "'maintenance' is not on" $sent
        Set-Page '<p>All systems normal</p><p>New FAQ added</p>'
        Test-Case 'phrase: other text changed: no notice' (Invoke-Task $a) 'No change' $sent
        Set-Page '<p>Planned maintenance Saturday 2 am</p>'
        $sent++
        Test-Case 'phrase appears: notice' (Invoke-Task $a) 'has appeared' $sent
    }
    if ($cd) {
        Write-Host "`nchangedetection.io safety" -ForegroundColor Cyan
        Test-Case 'private address refused unless allowed' (Invoke-Task @{ Url = "http://127.0.0.1:$port/private" }) 'private network' $sent
    }
} finally {
    $listener.Stop(); $ps.Stop(); $ps.Dispose()
    if ($Tmp.StartsWith([IO.Path]::GetTempPath()) -and (Test-Path $Tmp)) { Remove-Item -LiteralPath $Tmp -Recurse -Force -ErrorAction SilentlyContinue }
}
$c = if ($script:fail) { 'Red' } else { 'Green' }
Write-Host "`nPage watch: $($script:pass) passed, $($script:fail) failed." -ForegroundColor $c
if ($script:fail) { exit 1 }
