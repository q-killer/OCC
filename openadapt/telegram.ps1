# telegram.ps1 - two-way Telegram for away mode: send choices with A/B/C buttons, read your answers.
# Outbound HTTPS only: answers are fetched with getUpdates (long polling), so nothing on this computer listens on the
# network. The bot and chat come from the tgram://<token>/<chat id> line in notify.urls.
# Only your account is listened to: pair once by scanning the QR code on the page (it opens the bot with a one-time
# code: "/start <code>"), or by sending the bot "/pair <code>".
# Everything else that reaches the bot is ignored and logged.
# $env:OCC_TELEGRAM_API points it at a test server.

$script:TgApi = if ($env:OCC_TELEGRAM_API) { $env:OCC_TELEGRAM_API.TrimEnd('/') } else { 'https://api.telegram.org' }

function Get-TgConfig {
    $file = Join-Path $PSScriptRoot 'notify.urls'
    if (-not (Test-Path $file)) { return $null }
    $line = Get-Content $file -Encoding UTF8 | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^tgram://([^/]+)/([^/?\s]+)' } | Select-Object -First 1
    if (-not $line) { return $null }
    $null = $line -match '^tgram://([^/]+)/([^/?\s]+)'
    [pscustomobject]@{ Token = $Matches[1]; Chat = $Matches[2] }
}

function Invoke-Tg([string]$Method, $Body, [int]$TimeoutSec = 30) {
    $cfg = Get-TgConfig
    if (-not $cfg) { throw 'No Telegram address in notify.urls (Setup > Notices).' }
    Invoke-TgWith $cfg.Token $Method $Body $TimeoutSec
}
# The same with a token that isn't saved yet (connecting a new bot from the page).
function Invoke-TgWith([string]$Token, [string]$Method, $Body = @{}, [int]$TimeoutSec = 30) {
    $json = $Body | ConvertTo-Json -Compress -Depth 8
    try {
        $r = Invoke-RestMethod "$($script:TgApi)/bot$Token/$Method" -Method Post -ContentType 'application/json; charset=utf-8' `
                               -Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec $TimeoutSec
    } catch {
        # Telegram answers 401 for a wrong token and 409 when a webhook or another program is reading the bot.
        $code = try { [int]$_.Exception.Response.StatusCode } catch { 0 }
        if ($code -eq 401 -or $code -eq 404) { throw 'Telegram doesn''t know that bot token. Copy the whole token from BotFather (numbers, a colon, then letters).' }
        if ($code -eq 409) { throw 'Another program is reading this bot''s messages right now (away mode on another PC, or a webhook). Stop it, or make a new bot with BotFather.' }
        throw
    }
    if (-not $r.ok) { throw "Telegram ($Method): $($r.description)" }
    $r.result
}
# Saves (or replaces) the Telegram line in notify.urls; other notice services in it are kept.
function Set-TgConfig([string]$Token, [string]$Chat) {
    $file = Join-Path $PSScriptRoot 'notify.urls'
    $keep = if (Test-Path $file) { @(Get-Content $file -Encoding UTF8 | Where-Object { $_ -notmatch '^\s*tgram://' -and $_ -notmatch '^# Where notices go' }) } else { @() }
    $lines = @('# Where notices go (set from the page). Keep this file private: it holds tokens.', "tgram://$Token/$Chat") + ($keep | Where-Object { $_.Trim() })
    [IO.File]::WriteAllText($file, (($lines -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
}

# Letters become buttons under the message (tap = answer). Loud = sound and the @mention; quiet = arrives silently.
function Send-TgMessage([string]$Text, [string[]]$Letters = @(), [string]$DecisionId = '', [switch]$Loud, [string]$Mention = '') {
    $cfg = Get-TgConfig
    if ($Loud -and $Mention) { $Text = "$($Mention.Trim()) $Text" }
    if ($Text.Length -gt 4000) { $Text = $Text.Substring(0, 4000) + '...' }
    $b = [ordered]@{ chat_id = $cfg.Chat; text = $Text; disable_web_page_preview = $true; disable_notification = (-not $Loud) }
    if ($Letters.Count -and $DecisionId) {
        $row = @($Letters | ForEach-Object { [ordered]@{ text = $_; callback_data = "d:$DecisionId`:$_" } })
        $b.reply_markup = [ordered]@{ inline_keyboard = @(, $row) }
    }
    (Invoke-Tg 'sendMessage' $b).message_id
}

function Get-TgUpdates([long]$Offset, [int]$WaitSec = 20) {
    @(Invoke-Tg 'getUpdates' ([ordered]@{ offset = $Offset; timeout = $WaitSec; allowed_updates = @('message', 'callback_query') }) ($WaitSec + 15))
}

# After an answer: take the buttons away and say what was picked, so an old message can't be tapped twice.
function Close-TgChoice([long]$MessageId, [string]$Note) {
    $cfg = Get-TgConfig
    try { $null = Invoke-Tg 'editMessageReplyMarkup' ([ordered]@{ chat_id = $cfg.Chat; message_id = $MessageId; reply_markup = [ordered]@{ inline_keyboard = @() } }) } catch { }
    if ($Note) { try { $null = Invoke-Tg 'sendMessage' ([ordered]@{ chat_id = $cfg.Chat; text = $Note; reply_to_message_id = $MessageId; disable_notification = $true }) } catch { } }
}
function Confirm-TgButton([string]$CallbackId, [string]$Text = '') {
    try { $null = Invoke-Tg 'answerCallbackQuery' ([ordered]@{ callback_query_id = $CallbackId; text = $Text }) } catch { }
}
