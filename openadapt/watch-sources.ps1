# watch-sources.ps1 - where watch.ps1 gets new messages from. Each source returns messages in one shape:
#   Id, Source, Kind (mail|chat), From (address, or Teams display name), FromName, Subject, Body, Received
#
#   folder   a folder of .txt / .eml / .json files, one message each: the practice inbox, and the test suite's
#   ms365    Outlook mail and Teams chats through Softeria's ms-365-mcp-server (MIT): it does the Microsoft sign-in
#            and Graph calls; we only start it and ask it questions over a pipe. Only read tools are switched on.
#   outlook  classic Outlook on this PC (Windows), through Outlook's own programming interface. Not "new Outlook".

if (-not (Get-Command Get-KitPlatform -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'platform.ps1') }

function New-Message($Id, $Source, $Kind, $From, $FromName, $Subject, $Body, $Received) {
    [pscustomobject]@{ Id = $Id; Source = $Source; Kind = $Kind; From = ([string]$From).Trim(); FromName = ([string]$FromName).Trim()
                       Subject = ([string]$Subject).Trim(); Body = (ConvertTo-PlainText ([string]$Body)); Received = $Received }
}

# HTML mail and Teams messages arrive as HTML: keep the words, drop the markup.
function ConvertTo-PlainText([string]$s) {
    if ($s -notmatch '<[a-zA-Z/!]') { return $s.Trim() }
    $s = [regex]::Replace($s, '(?is)<(script|style|head)[^>]*>.*?</\1>', '')
    $s = [regex]::Replace($s, '(?i)<br\s*/?>|</(p|div|li|tr|h[1-6]|section|article|header|footer|table|ul|ol|blockquote|pre)>', "`n")
    $s = [regex]::Replace($s, '(?i)</(td|th)>', ' ')
    $s = [regex]::Replace($s, '<[^>]+>', '')
    $s = [Net.WebUtility]::HtmlDecode($s)
    ([regex]::Replace($s, "[ \t]+", ' ') -replace "(\r?\n\s*){3,}", "`n`n").Trim()
}

# "Dana Lee <dana@acme.com>"  ->  name, address
function Split-Address([string]$s) {
    $s = $s.Trim()
    if ($s -match '^\s*"?([^"<]*?)"?\s*<([^>]+)>\s*$') { return @($Matches[1].Trim(), $Matches[2].Trim().ToLower()) }
    if ($s -match '^[^@\s]+@[^@\s]+$') { return @('', $s.ToLower()) }
    @($s, $s)                                                                # a Teams display name
}

# ---------------- folder ----------------
function Get-FolderMessages($cfg) {
    $dir = if ([IO.Path]::IsPathRooted($cfg.path)) { $cfg.path } else { Join-Path $PSScriptRoot $cfg.path }
    New-Item -ItemType Directory -Force $dir | Out-Null
    foreach ($f in Get-ChildItem $dir -File | Where-Object { $_.Extension -in '.txt', '.eml', '.json' } | Sort-Object Name) {
        $raw = Get-Content $f.FullName -Raw -Encoding UTF8
        if (-not $raw) { continue }
        $hash = -join ([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($raw)) | Select-Object -First 8 | ForEach-Object { $_.ToString('x2') })
        $id = "folder:$($f.Name):$hash"
        if ($f.Extension -eq '.json') {
            $j = $raw | ConvertFrom-Json
            $name, $addr = Split-Address ([string]$j.from)
            if ($j.fromName) { $name = $j.fromName }
            New-Message $id 'folder' $(if ($j.kind) { $j.kind } else { 'mail' }) $addr $name $j.subject $j.body $f.LastWriteTime.ToString('o')
            continue
        }
        # .txt / .eml: header lines, a blank line, then the body (multipart mail: the first text/plain part)
        $parts = $raw -split "\r?\n\r?\n", 2
        $h = @{}; $last = $null
        foreach ($line in $parts[0] -split "\r?\n") {
            if ($line -match '^\s+\S' -and $last) { $h[$last] += ' ' + $line.Trim(); continue }        # folded header
            if ($line -match '^([A-Za-z-]+):\s*(.*)$') { $last = $Matches[1].ToLower(); $h[$last] = $Matches[2] }
        }
        $body = if ($parts.Count -gt 1) { $parts[1] } else { '' }
        if ($h['content-type'] -match 'boundary="?([^";]+)"?') {
            $b = [regex]::Escape($Matches[1])
            $plain = [regex]::Matches($body, "--$b\r?\n([\s\S]*?)(?=--$b)") | ForEach-Object { $_.Groups[1].Value } |
                     Where-Object { $_ -match '(?i)^content-type:\s*text/plain' } | Select-Object -First 1
            if ($plain) { $body = ($plain -split "\r?\n\r?\n", 2)[1] }
        }
        $name, $addr = Split-Address ([string]$h['from'])
        $kind = if ($h['kind'] -match 'chat|teams') { 'chat' } else { 'mail' }
        New-Message $id 'folder' $kind $addr $name $h['subject'] $body $f.LastWriteTime.ToString('o')
    }
}
function Complete-FolderMessage($cfg, $msg) {
    # Handled files move to done\ so the practice inbox shows what's been dealt with.
    $dir = if ([IO.Path]::IsPathRooted($cfg.path)) { $cfg.path } else { Join-Path $PSScriptRoot $cfg.path }
    $name = ($msg.Id -split ':')[1]
    $src = Join-Path $dir $name
    if (-not (Test-Path $src)) { return }
    $done = Join-Path $dir 'done'; New-Item -ItemType Directory -Force $done | Out-Null
    $dest = Join-Path $done $name
    if (Test-Path $dest) { $dest = Join-Path $done ("{0}-{1:HHmmss}{2}" -f [IO.Path]::GetFileNameWithoutExtension($name), (Get-Date), [IO.Path]::GetExtension($name)) }
    Move-Item $src $dest
}

# ---------------- ms365: a minimal MCP client over stdio ----------------
# MCP is JSON-RPC, one message per line. The server is started once and kept for the session.
$script:Mcp = $null
function Get-Ms365Entry {
    # tools/ms365/setup-ms365.ps1 installs a fixed copy here; its package.json says which file to run.
    $pkg = Join-Path $script:KitRoot 'tools/ms365/node_modules/@softeria/ms-365-mcp-server'
    $pj = Join-Path $pkg 'package.json'
    if (-not (Test-Path $pj)) { return $null }
    $meta = Get-Content $pj -Raw | ConvertFrom-Json
    $bin = if ($meta.bin -is [string]) { $meta.bin } else { @($meta.bin.PSObject.Properties)[0].Value }
    [pscustomobject]@{ Script = (Join-Path $pkg $bin); Version = $meta.version }
}
function Get-KitNode {
    $n = Find-KitExe 'node'
    if ($n) { return $n }
    $oh = Join-Path $script:KitRoot 'tools/openhands/node/node.exe'                 # Windows: Node from the OpenHands setup
    if (Test-Path $oh) { return $oh }
    $null
}
function Start-Ms365([bool]$Teams, [string]$ToolsFile = '') {
    $entry = Get-Ms365Entry
    if (-not $entry) { throw 'Microsoft 365 connector not installed: run tools/ms365/setup-ms365.ps1' }
    $node = Get-KitNode
    if (-not $node) { throw 'Node.js not found (setup-platform.ps1 puts it in bin/<system>/node)' }
    # The watcher gets reading tools only: nothing it starts can send, reply, move or delete. Away mode with
    # "send replies as me" starts its own copy with tools/ms365/reply-tools.txt.
    $tools = if ($ToolsFile) { $ToolsFile } else { Join-Path $script:KitRoot 'tools/ms365/read-only-tools.txt' }
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $node
    $a = @("`"$($entry.Script)`"", '--enabled-tools-file', "`"$tools`"")
    if ($Teams) { $a += '--org-mode' }
    $psi.Arguments = $a -join ' '
    $psi.UseShellExecute = $false; $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $p = [Diagnostics.Process]::Start($psi)
    $errLog = Join-Path $script:OaRoot 'logs/watch-ms365.err'
    $null = $p.StandardError.BaseStream                                       # drained in Read-McpLine so it can't block
    $script:Mcp = [pscustomobject]@{ Proc = $p; Id = 0; Version = $entry.Version; Tools = @(); ErrLog = $errLog; ErrTask = $p.StandardError.ReadToEndAsync(); Me = $null }
    $init = Invoke-Mcp 'initialize' @{ protocolVersion = '2025-06-18'; capabilities = @{}; clientInfo = @{ name = 'open-cruise-control'; version = '1.0' } } 60
    Send-McpRaw (@{ jsonrpc = '2.0'; method = 'notifications/initialized' } | ConvertTo-Json -Compress)
    $script:Mcp.Tools = @((Invoke-Mcp 'tools/list' @{} 60).tools)
    $init
}
function Send-McpRaw([string]$line) { $script:Mcp.Proc.StandardInput.WriteLine($line); $script:Mcp.Proc.StandardInput.Flush() }
function Invoke-Mcp([string]$Method, $Params, [int]$TimeoutSec = 90) {
    if (-not $script:Mcp -or $script:Mcp.Proc.HasExited) { throw 'Microsoft 365 connector is not running' }
    $script:Mcp.Id++; $id = $script:Mcp.Id
    Send-McpRaw (@{ jsonrpc = '2.0'; id = $id; method = $Method; params = $Params } | ConvertTo-Json -Compress -Depth 10)
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $t = $script:Mcp.Proc.StandardOutput.ReadLineAsync()
        while (-not $t.Wait(500)) { if ((Get-Date) -gt $deadline -or $script:Mcp.Proc.HasExited) { break } }
        if (-not $t.IsCompleted) { break }
        $line = $t.Result
        if ($null -eq $line) { throw 'Microsoft 365 connector stopped' }
        if (-not $line.Trim().StartsWith('{')) { continue }                      # stray log output
        $msg = try { $line | ConvertFrom-Json } catch { $null }
        if (-not $msg -or "$($msg.id)" -ne "$id") { continue }                   # notifications, other replies
        if ($msg.error) { throw "Microsoft 365 connector: $($msg.error.message)" }
        return $msg.result
    }
    Stop-Ms365
    throw "Microsoft 365 connector didn't answer $Method within $TimeoutSec s"
}
function Stop-Ms365 {
    if ($script:Mcp -and -not $script:Mcp.Proc.HasExited) { try { $script:Mcp.Proc.Kill() } catch { } }
    if ($script:Mcp) { try { [IO.File]::WriteAllText($script:Mcp.ErrLog, [string]$script:Mcp.ErrTask.Result) } catch { } }
    $script:Mcp = $null
}
# Call a tool; returns its JSON answer. Arguments are matched to the tool's own schema, so small naming differences
# between server versions ($top vs top) don't break us, and arguments a version doesn't have are simply not sent.
function Invoke-Ms365Tool([string]$Pattern, [hashtable]$Want) {
    $tool = $script:Mcp.Tools | Where-Object { $_.name -match $Pattern } | Select-Object -First 1
    if (-not $tool) { return $null }
    $props = @(); if ($tool.inputSchema -and $tool.inputSchema.properties) { $props = @($tool.inputSchema.properties.PSObject.Properties.Name) }
    $args2 = @{}
    foreach ($k in $Want.Keys) {
        $hit = $props | Where-Object { ($_ -replace '^\$', '') -ieq $k } | Select-Object -First 1
        if ($hit) { $args2[$hit] = $Want[$k] }
    }
    $r = Invoke-Mcp 'tools/call' @{ name = $tool.name; arguments = $args2 }
    if ($r.isError) { throw "$($tool.name): $((@($r.content) | ForEach-Object { $_.text }) -join ' ')" }
    $text = (@($r.content) | Where-Object { $_.type -eq 'text' } | ForEach-Object { $_.text }) -join ''
    try { $text | ConvertFrom-Json } catch { throw "$($tool.name) answered in a format I can't read (is TOON output switched on?)" }
}
function Get-Ms365Messages($cfg) {
    $teams = [bool]$cfg.teams
    if (-not $script:Mcp -or $script:Mcp.Proc.HasExited) { $null = Start-Ms365 $teams }
    if (-not $script:Mcp.Me) {
        $me = Invoke-Ms365Tool '^get-current-user$' @{}
        $script:Mcp.Me = [pscustomobject]@{ Id = [string]$me.id; Mail = ([string]$(if ($me.mail) { $me.mail } else { $me.userPrincipalName })).ToLower() }
    }
    $out = @()
    if ($cfg.mail -ne $false) {
        $sel = 'id,internetMessageId,subject,from,receivedDateTime,bodyPreview'
        $list = Invoke-Ms365Tool '^list-mail-folder-messages$' @{ mailFolderId = 'inbox'; top = 15; select = $sel; orderby = 'receivedDateTime desc' }
        if ($null -eq $list) { $list = Invoke-Ms365Tool '^list-mail-messages$' @{ top = 15; select = $sel; orderby = 'receivedDateTime desc' } }
        foreach ($m in @($list.value)) {
            $addr = ([string]$m.from.emailAddress.address).ToLower()
            if (-not $addr -or $addr -eq $script:Mcp.Me.Mail) { continue }       # never react to our own mail
            $out += New-Message "ms365-mail:$($m.id)" 'ms365' 'mail' $addr $m.from.emailAddress.name $m.subject $m.bodyPreview $m.receivedDateTime
        }
    }
    if ($teams) {
        $chats = Invoke-Ms365Tool '^list-chats$' @{ top = 20; orderby = 'lastMessagePreview/createdDateTime desc' }
        foreach ($c in @($chats.value) | Select-Object -First ([int]$(if ($cfg.max_chats) { $cfg.max_chats } else { 10 }))) {
            $msgs = Invoke-Ms365Tool '^list-chat-messages$' @{ chatId = $c.id; top = 5 }
            foreach ($m in @($msgs.value)) {
                if ($m.messageType -and $m.messageType -ne 'message') { continue }   # system events, not people
                $who = $m.from.user
                if (-not $who -or [string]$who.id -eq $script:Mcp.Me.Id) { continue }
                $out += New-Message "ms365-chat:$($c.id):$($m.id)" 'ms365' 'chat' $who.displayName $who.displayName $c.topic $m.body.content $m.createdDateTime
            }
        }
    }
    $out
}
# Full text only for messages we're about to act on (the list gives a 255-character preview).
function Get-Ms365FullBody($msg) {
    if ($msg.Kind -ne 'mail') { return $msg.Body }
    $id = $msg.Id.Substring('ms365-mail:'.Length)
    $m = Invoke-Ms365Tool '^get-mail-message$' @{ messageId = $id; id = $id }
    if ($m -and $m.body) { return (ConvertTo-PlainText ([string]$m.body.content)) }
    $msg.Body
}

# ---------------- classic Outlook (Windows) ----------------
function Get-OutlookMessages($cfg) {
    if (-not (Get-KitPlatform).IsWindows) { throw 'Classic Outlook is Windows-only' }
    $ol = try { [Runtime.InteropServices.Marshal]::GetActiveObject('Outlook.Application') } catch { $null }
    if (-not $ol) { throw 'Classic Outlook is not running (the "new Outlook" has no programming interface; use the ms365 source)' }
    $inbox = $ol.GetNamespace('MAPI').GetDefaultFolder(6)                       # 6 = Inbox
    $items = $inbox.Items; $items.Sort('[ReceivedTime]', $true)
    $since = (Get-Date).AddDays(-2)
    $n = 0; $out = @()
    foreach ($it in $items) {
        if (++$n -gt 25) { break }
        if ($it.Class -ne 43) { continue }                                       # 43 = mail item (skip meeting requests etc.)
        if ($it.ReceivedTime -lt $since) { break }
        $addr = [string]$it.SenderEmailAddress
        if ($it.SenderEmailType -eq 'EX') { try { $addr = $it.Sender.GetExchangeUser().PrimarySmtpAddress } catch { } }
        $out += New-Message "outlook:$($it.EntryID)" 'outlook' 'mail' $addr.ToLower() $it.SenderName $it.Subject $it.Body $it.ReceivedTime.ToString('o')
    }
    $out
}
