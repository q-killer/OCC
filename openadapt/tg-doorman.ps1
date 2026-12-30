# tg-doorman.ps1 - your Telegram bot while away mode is off: you can talk to it in plain words. Written by Claude.
# The tray icon calls Invoke-TgDoorman every 10 seconds. Outbound HTTPS only (getUpdates with no wait): nothing listens.
# It stays out of the way while away mode is on (away.ps1 reads the bot then) or while the page is connecting a phone.
# Only the paired Telegram account gets answers; anyone else is ignored.
#   plain words     answered by the local model (tg-chat.ps1, in the background); a request to do something runs at
#                   once as an agent run (like the page's runs), except one that would send, reply as you, delete, buy
#                   or submit: that comes back with Run it / Cancel. Taught tasks trusted for auto mode run at once.
#   while a run asks something: its question comes with buttons (tg-relay.ps1); a typed reply answers it too
#   /status  what OCC is doing     /stop  stop what you started from the phone     /away  turn on away mode     /help
if (-not (Get-Command Read-PhoneJson -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'tg-phone.ps1') }

function Get-DoormanHelp {
    "This is Open Cruise Control on $env:COMPUTERNAME. Just write what you want, in plain words: ask a question, or ask me to " +
    "do something on the PC (look something up, check a site, find a file) and I start on it. Anything that would send, reply " +
    "as you, delete, buy or submit waits for your Run it first. While it runs, its questions come here with buttons, plus a " +
    "line every 5 minutes and the result.`n" +
    "/status  what OCC is doing`n/stop  stop what you started from here`n/trust on|off  run what you ask this session without asking first`n/away  turn on away mode (it also watches your messages)`n/help  this"
}

function Get-DoormanStatus {
    $s = try { Get-OccStatus } catch { $null }
    if (-not $s) { return "OCC on $env:COMPUTERNAME is running, but I couldn't read its status." }
    $runs = @($s.AgentRuns | ForEach-Object { ($_.Task -replace '\s+', ' ') })
    @("OCC $($s.Version) on $env:COMPUTERNAME",
      $(if ($runs) { "Working on: $($runs -join '; ')" } else { 'Not working on anything.' }),
      "Page: $(if ($s.Page) { 'open' } else { 'closed' }). Model engine: $(if ($s.Ollama) { 'ready' } else { 'off' }).",
      $(if ($s.RestartReason) { "Windows is waiting to restart ($($s.RestartReason))." }),
      $(if (Test-SessionApprove) { 'Approve-all: on (I run what you ask this session without asking; /trust off to stop).' }),
      'Away mode: off.') -join "`n" -replace "`n+", "`n"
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

# The newest question a phone run is waiting on (a typed reply answers it), or $null.
function Get-OpenQuestion {
    $qs = Read-PhoneJson 'questions.json'
    $live = @($qs.GetEnumerator() | Where-Object { Test-PhoneRunAlive ([string]$_.Value.dir) } | Sort-Object { [string]$_.Value.asked } -Descending)
    if ($live) { [pscustomobject]@{ Token = $live[0].Key; Q = $live[0].Value } } else { $null }
}

function Invoke-DoormanText($Cfg, [string]$Chat, [string]$Text) {
    $t = $Text.Trim()
    if ($t -match '^/start\b') { return (Get-DoormanHelp) }                  # an old pairing link tapped again
    if ($t -match '^/help\b') { return (Get-DoormanHelp) }
    if ($t -match '^/status\b') {
        $mine = @(Get-PhoneRuns | ForEach-Object { $_.task })
        return ((Get-DoormanStatus) + $(if ($mine) { "`nStarted from here and still running: $($mine -join '; ')" } else { '' }))
    }
    if ($t -match '^/away\b') { return (Start-DoormanAway) }
    if ($t -match '^/trust\b') {
        if ($t -match '\boff\b') { Set-SessionApprove $false; return 'Approve-all is off. I''ll ask again before anything that sends, replies as you, deletes, buys or submits.' }
        if ($t -match '\b(on|all|yes)\b') { Set-SessionApprove $true; return 'Approve-all is on for this session. I''ll run what you ask without asking first - send, reply, delete, buy and submit included. It lapses after a while on its own, or send /trust off. (Away mode is unchanged.)' }
        return 'Approve-all is ' + $(if (Test-SessionApprove) { 'ON - I run what you ask without asking first (/trust off to stop).' } else { 'OFF - I ask before anything that sends, replies, deletes, buys or submits. Send /trust on to approve everything for this session.' })
    }
    if ($t -match '^/stop\b') {
        $mine = @(Get-PhoneRuns)
        foreach ($r in $mine) { [IO.File]::WriteAllText((Join-Path $r.dir 'stop'), (Get-Date).ToString('o')) }
        return $(if ($mine) { "Stopping $($mine.Count) run(s) after the current step." } else { 'Nothing started from here is running.' })
    }
    if ($t -match '^/(do|pending|log)\b') { return 'No need for commands: just write what you want. (/do and the rest are away-mode commands.)' }
    if ($t -match '^/') { return (Get-DoormanHelp) }
    $open = Get-OpenQuestion                                                  # a run is waiting for an answer: this is it
    if ($open) {
        Send-RunAnswer ([string]$open.Q.dir) ([string]$open.Q.qid) $t
        $qs = Read-PhoneJson 'questions.json'; $qs.Remove($open.Token); Save-PhoneJson 'questions.json' $qs
        Clear-PhoneButtons ([long]$open.Q.message)
        return "Told it: $t"
    }
    New-Item -ItemType Directory -Force $script:PhoneDir | Out-Null           # plain words: the model answers, in the background
    $f = Join-Path $script:PhoneDir ("in-" + (Get-Date -Format 'yyyyMMddHHmmssfff') + '.txt')
    [IO.File]::WriteAllText($f, $t, (New-Object Text.UTF8Encoding($false)))
    # the newest message's worker answers everything since OCC last spoke; older workers still thinking step aside
    [IO.File]::WriteAllText((Join-Path $script:PhoneDir 'latest.txt'), (Split-Path $f -Leaf))
    try { $null = Invoke-TgWith $Cfg.Token 'sendChatAction' ([ordered]@{ chat_id = $Chat; action = 'typing' }) 8 } catch { }
    $null = Start-PhoneHelper 'tg-chat.ps1' @('-MessageFile', $f)
    $null                                                                      # tg-chat.ps1 sends the answer
}

function Invoke-DoormanButton($Cfg, $Cb) {
    $data = [string]$Cb.data
    $say = ''; $toast = ''
    if ($data -match '^p:([a-z0-9]{8}):(run|no|all)$') {                      # a suggested task: Run it / Always this session / Cancel
        $ptok = $Matches[1]; $act = $Matches[2]
        $props = Read-PhoneJson 'proposals.json'; $p = $props[$ptok]
        if (-not $p) { $toast = 'That one is gone.' }
        else {
            $props.Remove($ptok); Save-PhoneJson 'proposals.json' $props
            Clear-PhoneButtons ([long]$p.message)
            if ($act -eq 'no') { $toast = 'Cancelled.'; $say = 'Cancelled.' }
            else {
                if ($act -eq 'all') { Set-SessionApprove $true }               # from now on, run without asking this session
                $j = if ([string]$p.journey) { Get-KitJourneys $PSScriptRoot | Where-Object { $_.id -eq [string]$p.journey } | Select-Object -First 1 } else { $null }
                $vals = [ordered]@{}; if ($p.values) { foreach ($v in $p.values.PSObject.Properties) { $vals[$v.Name] = [string]$v.Value } }
                try { $null = Start-PhoneRun ([string]$p.task) $j $vals $(if ($p.background) { [string]$p.background } else { Get-PhoneBackground 3 }); $toast = $(if ($act -eq 'all') { 'Approving all this session.' } else { 'Started.' }); $say = "Started: $($p.task)`nI'll send any question it has, a line every 5 minutes, and the result. /stop stops it.$(if ($act -eq 'all') { "`nApprove-all is on - I'll run what you ask this session without asking first. /trust off to stop." })" }
                catch { $toast = 'Could not start.'; $say = "Couldn't start it: $($_.Exception.Message)" }
            }
        }
    } elseif ($data -match '^q:([a-z0-9]{8}):(\d)$') {                         # an answer to a run's question
        $qs = Read-PhoneJson 'questions.json'; $q = $qs[$Matches[1]]
        if (-not $q) { $toast = 'Already answered.' }
        else {
            $choice = [string]@($q.choices)[[int]$Matches[2]]
            Send-RunAnswer ([string]$q.dir) ([string]$q.qid) $choice
            $qs.Remove($Matches[1]); Save-PhoneJson 'questions.json' $qs
            Clear-PhoneButtons ([long]$q.message)
            $toast = $choice; $say = "You chose: $choice"
        }
    } else { $toast = 'Not mine.' }                                            # away mode's buttons, from before
    try { $null = Invoke-TgWith $Cfg.Token 'answerCallbackQuery' ([ordered]@{ callback_query_id = $Cb.id; text = $toast }) 8 } catch { }
    if ($say) { $null = Send-Phone $say -Quiet }
}

# One round: read what's new, answer the owner. Returns how many messages and buttons it handled (for the log and tests).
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
    $ups = @(Invoke-TgWith $cfg.Token 'getUpdates' ([ordered]@{ offset = [long]$tg.offset; timeout = 0; allowed_updates = @('message', 'callback_query') }) 8)
    if (-not $ups.Count) { return 0 }
    $n = 0; $plain = @()
    foreach ($u in $ups) {
        $tg.offset = [long]$u.update_id + 1
        $from = if ($u.callback_query) { $u.callback_query.from } else { $u.message.from }
        $m = if ($u.callback_query) { $u.callback_query.message } else { $u.message }
        if (-not $m -or $m.chat.type -ne 'private' -or -not $from -or $from.is_bot) { continue }
        $chat = [string]$m.chat.id
        if (-not $tg.user_id) {                                              # not paired: say how, nothing else
            if ($u.message) { $null = try { Invoke-TgWith $cfg.Token 'sendMessage' ([ordered]@{ chat_id = $chat; text = 'Not connected yet. On the PC: Open Cruise Control > Modules > Phone notices > Connect Telegram.' }) 8 } catch { } }
            $n++; continue
        }
        if ([long]$from.id -ne [long]$tg.user_id) { continue }               # someone else: ignored
        $n++
        if ($u.callback_query) { Invoke-DoormanButton $cfg $u.callback_query; continue }
        $text = [string]$u.message.text
        if (-not $text.Trim()) { $null = Send-Phone 'I can only read text for now.' -Quiet; continue }
        Add-PhoneChat 'owner' $text
        if ($text.Trim() -notmatch '^/') { $plain += $text.Trim(); continue }    # plain words: together, after the loop
        $reply = Invoke-DoormanText $cfg $chat $text
        if ($reply) { $null = Send-Phone $reply }
    }
    if ($plain) {                       # several messages in one round ("Yes please." "And it's for two people.") = one
        $reply = Invoke-DoormanText $cfg $chat ($plain -join "`n")
        if ($reply) { $null = Send-Phone $reply }
    }
    New-Item -ItemType Directory -Force $script:AwayDir | Out-Null
    # Re-read before saving: the page or away mode may have paired someone meanwhile; only the offset is ours.
    $now = if (Test-Path $tgf) { try { Get-Content $tgf -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null } }
    if ($now) { $now.offset = [math]::Max([long]$now.offset, [long]$tg.offset); $tg = $now }
    [IO.File]::WriteAllText($tgf, ($tg | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
    $n
}
