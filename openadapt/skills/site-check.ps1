<#
  site-check.ps1 - are these websites and services up, and when do their security certificates run out? Read-only.
    site-check.ps1 -Sites "intranet.contoso.com, https://portal.vendor.com/login"
    site-check.ps1                      (no -Sites: the list in skills/sites.txt, one per line)
  Prints one line per site, saves logs/site-check.json (the daily summary reads it), and sends a notice if any site
  is down or its certificate expires within -WarnDays.
#>
param([string]$Sites = '', [int]$WarnDays = 21, [ValidateSet('problems', 'always', 'never')][string]$Notify = 'problems')
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
. (Join-Path $Root 'notify.ps1')
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13 } catch { try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { } }

$list = @($Sites -split '[,;\s]+' | Where-Object { $_ })
$file = Join-Path $PSScriptRoot 'sites.txt'
if (-not $list -and (Test-Path $file)) { $list = @(Get-Content $file | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }) }
if (-not $list) { throw "No sites given. Name them in your request, or list them (one per line) in $file." }

# The certificate is read straight from the TLS handshake, so an expired or wrong-name certificate is still reported.
function Get-CertInfo([string]$HostName, [int]$Port) {
    $tcp = New-Object Net.Sockets.TcpClient
    try {
        $ar = $tcp.BeginConnect($HostName, $Port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(8000)) { throw 'no answer on port ' + $Port }
        $tcp.EndConnect($ar)
        $script:sslErr = 'None'
        $cb = [Net.Security.RemoteCertificateValidationCallback] { param($s, $c, $ch, $e) $script:sslErr = "$e"; $true }
        $ssl = New-Object Net.Security.SslStream($tcp.GetStream(), $false, $cb)
        $ssl.ReadTimeout = 8000
        $ssl.AuthenticateAsClient($HostName)
        $cert = New-Object Security.Cryptography.X509Certificates.X509Certificate2($ssl.RemoteCertificate)
        $ssl.Dispose()
        [pscustomobject]@{ Expires = $cert.NotAfter; Days = [int][math]::Floor(($cert.NotAfter - (Get-Date)).TotalDays); Issuer = ($cert.Issuer -replace '^.*?CN=([^,]+).*$', '$1'); Problem = $(if ($script:sslErr -ne 'None') { $script:sslErr }) }
    } finally { $tcp.Close() }
}

$results = foreach ($s in $list) {
    $u = if ($s -match '^https?://') { $s } else { "https://$s" }
    $uri = [uri]$u
    $r = [ordered]@{ site = $u; up = $false; status = $null; ms = $null; certDays = $null; certExpires = $null; problem = $null }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $resp = Invoke-WebRequest $u -UseBasicParsing -TimeoutSec 15 -MaximumRedirection 5 -Method Get
        $r.status = [int]$resp.StatusCode; $r.up = $true
    } catch {
        $code = try { [int]$_.Exception.Response.StatusCode } catch { 0 }
        if ($code) { $r.status = $code; $r.up = $code -lt 500; if ($code -ge 400) { $r.problem = "HTTP $code" } }      # 401/403 = up, just locked
        else { $r.problem = ($_.Exception.Message -split "`n")[0] }
    }
    $r.ms = [int]$sw.ElapsedMilliseconds
    if ($uri.Scheme -eq 'https') {
        try {
            $c = Get-CertInfo $uri.Host $(if ($uri.Port -gt 0) { $uri.Port } else { 443 })
            $r.certDays = $c.Days; $r.certExpires = $c.Expires.ToString('yyyy-MM-dd')
            if ($c.Problem) {
                $why = (($c.Problem -split ',\s*') | ForEach-Object { @{ RemoteCertificateChainErrors = 'not trusted (self-signed or unknown issuer)'; RemoteCertificateNameMismatch = "name doesn't match the site"; RemoteCertificateNotAvailable = 'none sent' }[$_.Trim()] } | Where-Object { $_ }) -join ', '
                if (-not $r.up -and -not $r.status) { $r.up = $true; $r.problem = $null }   # it answered; the browser warning is the problem
                $r.problem = (@($r.problem, "certificate $why") | Where-Object { $_ }) -join '; '
            }
            elseif ($c.Days -lt $WarnDays) { $r.problem = (@($r.problem, "certificate expires in $($c.Days) day(s)") | Where-Object { $_ }) -join '; ' }
        } catch { if ($r.up) { $r.problem = (@($r.problem, "couldn't read certificate: $($_.Exception.Message)") | Where-Object { $_ }) -join '; ' } }
    }
    [pscustomobject]$r
}

foreach ($r in $results) {
    $tag = if (-not $r.up) { 'DOWN' } elseif ($r.problem) { 'WARN' } else { 'OK  ' }
    $cert = if ($null -ne $r.certDays) { "cert $($r.certDays) days" } else { '' }
    Write-Host ("{0} {1,-45} {2,-4} {3,6} ms  {4}  {5}" -f $tag, $r.site, $r.status, $r.ms, $cert, $r.problem) -ForegroundColor @{ 'DOWN' = 'Red'; 'WARN' = 'Yellow'; 'OK  ' = 'Green' }[$tag]
}
$logDir = Join-Path $Root 'logs'; New-Item -ItemType Directory -Force $logDir | Out-Null
([ordered]@{ time = (Get-Date).ToString('o'); results = @($results) } | ConvertTo-Json -Depth 5) | Set-Content (Join-Path $logDir 'site-check.json') -Encoding UTF8
$bad = @($results | Where-Object { -not $_.up -or $_.problem })
Write-Host "`n$($results.Count) checked, $(@($results | Where-Object up).Count) up, $($bad.Count) need attention."
if (($Notify -eq 'always') -or ($Notify -eq 'problems' -and $bad)) {
    $body = if ($bad) { ($bad | ForEach-Object { "$($_.site): $(if (-not $_.up) { 'DOWN - ' })$($_.problem)" }) -join "`n" } else { "All $($results.Count) sites up." }
    $null = Send-Notice -Title $(if ($bad) { "Site check: $($bad.Count) need attention" } else { 'Site check: all good' }) -Body $body
}
