# notify.ps1 - tell the person something, wherever they asked to be told. Used by watch.ps1.
#
# Where notices go: notify.urls next to this file (kept private: it holds tokens), one destination per line:
#   tgram://<bot token>/<chat id>        Telegram (via Apprise, or directly if Apprise isn't installed)
#   discord://... mailto://... ntfy://... and the other services Apprise supports (https://github.com/caronc/apprise)
#   file:<path>                          append each notice as a JSON line (tests, or another program to read)
#   console                              print it
# Lines starting with # are ignored. No notify.urls = notices are printed and kept in the page's Inbox only.
#
# Privacy: a notice carries who it's from, the subject and what the kit suggests - not the message body - unless
# watch.json sets "notify_preview": true. Bodies stay on this computer.

if (-not (Get-Command Get-KitPython -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'platform.ps1') }
if (-not (Get-Command Test-AwayOn -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'away-lib.ps1') }

function Get-NotifyTargets([string]$File = (Join-Path $PSScriptRoot 'notify.urls')) {
    if (-not (Test-Path $File)) { return @('console') }
    @(Get-Content $File -Encoding UTF8 | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
}

# Telegram straight from PowerShell, so the most common destination works even without Python/Apprise.
function Send-TelegramDirect([string]$Url, [string]$Title, [string]$Body) {
    if ($Url -notmatch '^tgram://([^/]+)/([^/?]+)') { throw "not a Telegram address" }
    $token = $Matches[1]; $chat = $Matches[2]
    $text = if ($Title) { "$Title`n$Body" } else { $Body }
    if ($text.Length -gt 3900) { $text = $text.Substring(0, 3900) + '...' }           # Telegram's limit is 4096
    $payload = @{ chat_id = $chat; text = $text; disable_web_page_preview = $true } | ConvertTo-Json -Compress
    $api = if ($env:OCC_TELEGRAM_API) { $env:OCC_TELEGRAM_API.TrimEnd('/') } else { 'https://api.telegram.org' }
    $r = Invoke-RestMethod "$api/bot$token/sendMessage" -Method Post -ContentType 'application/json; charset=utf-8' `
                           -Body ([Text.Encoding]::UTF8.GetBytes($payload)) -TimeoutSec 20
    if (-not $r.ok) { throw "Telegram said: $($r.description)" }
}

# Apprise through the kit's Python. Title, body and addresses go in on stdin as JSON, never on a command line.
function Send-Apprise([string[]]$Urls, [string]$Title, [string]$Body) {
    $py = Get-KitPython
    if (-not $py) { throw 'Apprise needs the kit Python (setup-openadapt.ps1 / setup-platform.ps1 -OpenAdapt)' }
    $code = 'import sys,json' + "`n" + 'try:' + "`n" + '    import apprise' + "`n" + 'except ImportError:' + "`n" + '    sys.exit(3)' + "`n" +
            'd=json.load(sys.stdin)' + "`n" + 'a=apprise.Apprise()' + "`n" + 'for u in d["urls"]: a.add(u)' + "`n" +
            'sys.exit(0 if a.notify(title=d["title"], body=d["body"]) else 1)'
    $json = @{ urls = $Urls; title = $Title; body = $Body } | ConvertTo-Json -Compress
    $json | & $py -c $code 2>$null | Out-Null
    switch ($LASTEXITCODE) { 0 { return } 3 { throw "Apprise isn't installed: & '$py' -m pip install apprise" } default { throw 'Apprise could not deliver the notice' } }
}

# Returns one result per destination: @{ Target; Ok; Error }. Never throws: a notice that can't be sent must not stop the watcher.
function Send-Notice {
    param([Parameter(Mandatory)][string]$Title, [Parameter(Mandatory)][string]$Body, [hashtable]$Data, [string[]]$Targets)
    if (-not $Targets) { $Targets = Get-NotifyTargets }
    $results = @()
    # Away mode: the notice becomes an alert with choices on your phone (away.ps1 sends it), so Telegram isn't sent
    # twice. If away mode has stopped answering (no heartbeat for 3 minutes), notices go out the normal way again.
    if (Test-AwayOn) {
        $null = Add-AwayEvent @{ type = 'alert'; title = $Title; body = $Body }
        $Targets = @($Targets | Where-Object { $_ -notlike 'tgram://*' })
        $results += @{ Target = 'away mode'; Ok = $true }
        if (-not $Targets) { return $results }
    }
    $allow = if (Get-Command Get-KitPolicy -ErrorAction SilentlyContinue) { (Get-KitPolicy).notify_allow } else { $null }
    if ($null -ne $allow) {                                                  # policy.json: only services IT allows
        $scheme = { param($t) if ($t -eq 'console') { 'console' } elseif ($t -like 'file:*') { 'file' } else { ($t -split '://')[0].ToLower() } }
        foreach ($t in @($Targets | Where-Object { $allow -notcontains (& $scheme $_) })) { $results += @{ Target = (& $scheme $t); Ok = $false; Error = 'not allowed by your organization' } }
        $Targets = @($Targets | Where-Object { $allow -contains (& $scheme $_) })
    }
    $apprise = @()
    foreach ($t in $Targets) {
        try {
            if ($t -eq 'console') { Write-Host "[notice] $Title - $Body" -ForegroundColor Magenta; $results += @{ Target = 'console'; Ok = $true }; continue }
            if ($t -like 'file:*') {
                $f = $t.Substring(5)
                $line = [ordered]@{ time = (Get-Date).ToString('o'); title = $Title; body = $Body; data = $Data } | ConvertTo-Json -Compress -Depth 6
                New-Item -ItemType Directory -Force (Split-Path $f) -ErrorAction SilentlyContinue | Out-Null
                Add-Content -Path $f -Value $line -Encoding UTF8
                $results += @{ Target = 'file'; Ok = $true }; continue
            }
            $apprise += $t
        } catch { $results += @{ Target = $t; Ok = $false; Error = $_.Exception.Message } }
    }
    if ($apprise) {
        $sent = $false
        try { Send-Apprise $apprise $Title $Body; $sent = $true; $results += @{ Target = 'apprise'; Ok = $true } }
        catch {
            $why = $_.Exception.Message
            # Without Apprise, Telegram still works directly; other services need Apprise.
            foreach ($u in $apprise) {
                if ($u -like 'tgram://*') {
                    try { Send-TelegramDirect $u $Title $Body; $results += @{ Target = 'telegram'; Ok = $true } }
                    catch { $results += @{ Target = 'telegram'; Ok = $false; Error = $_.Exception.Message } }
                } else { $results += @{ Target = ($u -replace '://.*', '://...'); Ok = $false; Error = $why } }
            }
        }
    }
    $results
}
