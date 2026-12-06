# away-lib.ps1 - what every part of the kit needs to know about away mode (used by away.ps1, watch.ps1, notify.ps1,
# frontdoor.ps1). Away mode itself: away.ps1.
#
# Files (logs/away, or $env:OCC_AWAY_DIR for tests):
#   state.json      on/off, since when, heartbeat (away.ps1 writes it every round; stale = not really on)
#   queue.jsonl     things that happened that may need a decision (messages, alerts, requests from the phone)
#   decisions.json  the lettered choices it sent, and what was picked
#   journal.jsonl   everything it did, each line chained to the one before by SHA-256 (Test-AwayJournal checks it)

$script:AwayDir = if ($env:OCC_AWAY_DIR) { $env:OCC_AWAY_DIR } else { Join-Path $PSScriptRoot 'logs/away' }

function Get-AwaySettings {
    $f = Join-Path $PSScriptRoot 'settings.json'
    $s = if (Test-Path $f) { try { (Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json).away } catch { $null } } else { $null }
    $d = [ordered]@{
        directives          = [ordered]@{ messages = $true; respond = $true; alerts = $true; updates = $false; jobs = $true }
        mention             = ''          # your Telegram @username: added to important events (in a group chat it rings even when muted)
        important_senders   = @()         # these always count as important (addresses or names, * allowed)
        share_text          = $true       # send a short summary of each message to Telegram (Telegram bot chats aren't end-to-end encrypted)
        send_as_me          = $false      # let it send replies as you (needs risk_accepted; see the page's Away settings)
        risk_accepted       = ''          # when you accepted the risk of send_as_me (ISO time), set by the page
        reply_footer        = 'Sent by my assistant while I''m away.'
        decision_minutes    = 180         # unanswered choices expire after this: nothing is done
        end_on_return       = $true       # back at the keyboard: away mode ends and you get the briefing
        poll_seconds        = 20
    }
    if ($s) {
        foreach ($p in $s.PSObject.Properties) {
            if ($p.Name -eq 'directives' -and $p.Value) { foreach ($q in $p.Value.PSObject.Properties) { $d.directives[$q.Name] = [bool]$q.Value } }
            elseif ($d.Contains($p.Name)) { $d[$p.Name] = $p.Value }
        }
    }
    $d.CanSendAsMe = [bool]$d.send_as_me -and [bool]$d.risk_accepted
    $d
}

function Get-AwayState {
    $f = Join-Path $script:AwayDir 'state.json'
    if (Test-Path $f) { try { return Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } catch { } }
    [pscustomobject]@{ on = $false }
}
function Save-AwayState($State) {
    New-Item -ItemType Directory -Force $script:AwayDir | Out-Null
    [IO.File]::WriteAllText((Join-Path $script:AwayDir 'state.json'), ($State | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
}
# Times come back from JSON as text (Windows PowerShell 5.1) or as dates (PowerShell 7): accept both, never the
# computer's regional format.
function ConvertTo-AwayTime($v) {
    if ($v -is [datetime]) { return $v }
    if (-not $v) { return $null }
    try { [datetime]::Parse([string]$v, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) } catch { $null }
}
function Format-AwayTime($v) { $t = ConvertTo-AwayTime $v; if ($t) { $t.ToString('o') } else { '' } }
# On = away.ps1 is running and said so in the last 3 minutes (a crashed loop must not swallow notices).
function Test-AwayOn {
    $s = Get-AwayState
    if (-not $s.on -or -not $s.heartbeat) { return $false }
    $t = ConvertTo-AwayTime $s.heartbeat
    [bool]($t -and ((Get-Date) - $t).TotalSeconds -lt 180)
}

function Add-AwayEvent([hashtable]$Event) {
    New-Item -ItemType Directory -Force $script:AwayDir | Out-Null
    $Event.qid = (Get-Date -Format 'yyyyMMddHHmmssfff') + '-' + (Get-Random -Maximum 99999)
    $Event.time = (Get-Date).ToString('o')
    Add-Content -Path (Join-Path $script:AwayDir 'queue.jsonl') -Value ($Event | ConvertTo-Json -Compress -Depth 8) -Encoding UTF8
    $Event.qid
}

# ---- the journal: append-only, each entry carries the SHA-256 of the previous one --------------------------------
function Get-Sha256([string]$Text) {
    -join ([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)) | ForEach-Object { $_.ToString('x2') })
}
function Write-AwayJournal([string]$Kind, [string]$Text, $Data = $null) {
    New-Item -ItemType Directory -Force $script:AwayDir | Out-Null
    $f = Join-Path $script:AwayDir 'journal.jsonl'
    $prev = '0' * 64; $seq = 0
    if (Test-Path $f) {
        $last = Get-Content $f -Tail 1 -Encoding UTF8
        if ($last) { $l = $last | ConvertFrom-Json; $prev = $l.hash; $seq = [int]$l.seq + 1 }
    }
    $e = [ordered]@{ seq = $seq; time = (Get-Date).ToString('o'); kind = $Kind; text = $Text; data = $Data; prev = $prev }
    $body = $e | ConvertTo-Json -Compress -Depth 8
    # The hash covers the exact text written (re-encoding JSON isn't byte-stable across PowerShell versions).
    $line = $body.Substring(0, $body.Length - 1) + ',"hash":"' + (Get-Sha256 $body) + '"}'
    Add-Content -Path $f -Value $line -Encoding UTF8
}
# Recomputes every link. Editing, deleting or reordering any line breaks the chain from there on.
function Test-AwayJournal {
    $f = Join-Path $script:AwayDir 'journal.jsonl'
    if (-not (Test-Path $f)) { return [pscustomobject]@{ ok = $true; count = 0; brokenAt = $null } }
    $prev = '0' * 64; $n = 0
    foreach ($line in Get-Content $f -Encoding UTF8) {
        if (-not $line.Trim()) { continue }
        $m = [regex]::Match($line, '^(\{.*),"hash":"([0-9a-f]{64})"\}$')
        $bad = -not $m.Success
        if (-not $bad) {
            $body = $m.Groups[1].Value + '}'
            $e = $body | ConvertFrom-Json
            $bad = (Get-Sha256 $body) -ne $m.Groups[2].Value -or $e.prev -ne $prev -or [int]$e.seq -ne $n
        }
        if ($bad) { return [pscustomobject]@{ ok = $false; count = $n; brokenAt = $n } }
        $prev = $m.Groups[2].Value; $n++
    }
    [pscustomobject]@{ ok = $true; count = $n; brokenAt = $null }
}
