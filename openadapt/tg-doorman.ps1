# tg-doorman.ps1 - answers your Telegram bot while away mode is off, so it never just goes quiet. Written by Claude.
# The tray icon calls Invoke-TgDoorman every 10 seconds. Outbound HTTPS only (getUpdates with no wait): nothing listens.
# It stays out of the way: while away mode is on (away.ps1 reads the bot then) or while the page is connecting a phone.
# Only the paired Telegram account gets answers; anyone else is ignored. Commands:
#   /help (or anything)  what it can do        /status  what OCC is doing now        /away  turn on away mode
if (-not (Get-Command Invoke-TgWith -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'telegram.ps1') }
if (-not (Get-Command Test-AwayOn -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'away-lib.ps1') }

function Get-DoormanHelp {
    "This is Open Cruise Control on $env:COMPUTERNAME. Away mode is off, so I can do a few things:`n" +
    "/status  what OCC is doing right now`n" +
    "/away  turn on away mode; then I pass on your messages and notices, you pick replies with A/B/C, and /do <request> runs a task`n" +
    "/help  this list`n" +
    'Notices (finished tasks, problems) come here either way.'
}

function Get-DoormanStatus {
    $s = try { Get-OccStatus } catch { $null }
    if (-not $s) { return "OCC on $env:COMPUTERNAME is running, but I couldn't read its status." }
    $runs = @($s.AgentRuns | ForEach-Object { ($_.Task -replace '\s+', ' ') })
    @("OCC $($s.Version) on $env:COMPUTERNAME",
      $(if ($runs) { "Working on: $($runs -join '; ')" } else { 'Not working on anything.' }),
      "Page: $(if ($s.Page) { 'open' } else { 'closed' }). Model engine: $(if ($s.Ollama) { 'ready' } else { 'off' }).",
      $(if ($s.RestartReason) { "Windows is waiting to restart ($($s.RestartReason))." }),
      'Away mode: off. Send /away to turn it on.') -join "`n" -replace "`n+", "`n"
}

function Start-DoormanAway {
    if (Test-AwayOn) { return 'Away mode is already on.' }
    if (-not (Get-KitPolicy).unattended) { return 'Your organization has switched off unattended runs, so away mode is off here.' }
    $log = Join-Path $PSScriptRoot 'logs'; New-Item -ItemType Directory -Force $log | Out-Null
    $sp = @{ FilePath = (Get-KitShell); ArgumentList = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'away.ps1')`""; PassThru = $true
             WorkingDirectory = $PSScriptRoot; WindowStyle = 'Hidden'
             RedirectStandardOutput = (Join-Path $log 'away.out'); RedirectStandardError = (Join-Path $log 'away.err') }
    $null = Start-Process @sp
    'Turning on away mode. It says hello here when it is ready (about half a minute).'
}

# One round: read what's new, answer the owner. Returns how many messages it handled (for the log and the tests).
function Invoke-TgDoorman {
    $cfg = Get-TgConfig
    if (-not $cfg) { return 0 }
    if (Test-AwayOn) { return 0 }                                           # away mode reads the bot itself
    $tc = Join-Path $script:AwayDir 'tg-connect.json'
    if (Test-Path $tc) {                                                     # the page is connecting a phone
        $p = try { Get-Content $tc -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null }
        if ($p -and (Get-Date) -lt [datetime]$p.expires) { return 0 }
    }
    $tgf = Join-Path $script:AwayDir 'tg.json'
    $tg = if (Test-Path $tgf) { try { Get-Content $tgf -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null } }
    if (-not $tg) { $tg = [pscustomobject]@{ offset = 0; user_id = $null; username = '' } }
    $ups = @(Invoke-TgWith $cfg.Token 'getUpdates' ([ordered]@{ offset = [long]$tg.offset; timeout = 0; allowed_updates = @('message') }) 8)
    if (-not $ups.Count) { return 0 }
    $n = 0
    foreach ($u in $ups) {
        $tg.offset = [long]$u.update_id + 1
        $m = $u.message
        if (-not $m -or $m.chat.type -ne 'private' -or -not $m.from -or $m.from.is_bot) { continue }
        $chat = $m.chat.id
        if (-not $tg.user_id) {                                              # not paired: say how, nothing else
            $null = try { Invoke-TgWith $cfg.Token 'sendMessage' ([ordered]@{ chat_id = $chat; text = 'Not connected yet. On the PC: Open Cruise Control > Modules > Phone notices > Connect Telegram.' }) 8 } catch { }
            $n++; continue
        }
        if ([long]$m.from.id -ne [long]$tg.user_id) { continue }             # someone else: ignored
        $t = ([string]$m.text).Trim()
        $reply = switch -Regex ($t) {
            '^/status' { Get-DoormanStatus; break }
            '^/away\b' { Start-DoormanAway; break }
            '^/do\s' { "Away mode is off, so I can't run requests yet. Send /away first, then /do again."; break }
            '^/(stop|pending|log)\b' { 'Away mode is off, so there is nothing to stop or answer. /away turns it on.'; break }
            default { Get-DoormanHelp }
        }
        $null = try { Invoke-TgWith $cfg.Token 'sendMessage' ([ordered]@{ chat_id = $chat; text = $reply }) 8 } catch { }
        $n++
    }
    New-Item -ItemType Directory -Force $script:AwayDir | Out-Null
    # Re-read before saving: the page or away mode may have paired someone meanwhile; only the offset is ours.
    $now = if (Test-Path $tgf) { try { Get-Content $tgf -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null } }
    if ($now) { $now.offset = [math]::Max([long]$now.offset, [long]$tg.offset); $tg = $now }
    [IO.File]::WriteAllText($tgf, ($tg | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
    $n
}
