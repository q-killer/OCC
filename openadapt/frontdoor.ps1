<#
  frontdoor.ps1 - Open Cruise Control's window: a page in your browser that only this computer can open.
  Started by Open-Cruise-Control (Windows .bat / Mac .command / Linux .sh). Nothing to install, no admin/root.

  Tight by design:
    - listens on 127.0.0.1 only (not reachable from the network, no firewall prompt), on a random free port
    - every request must carry a one-time token made at start-up (other programs on this PC can't drive it)
    - only Host 127.0.0.1:<port> / localhost:<port> is accepted (blocks web pages that try DNS tricks)
    - stops when you press Quit, close this window, or after -IdleMinutes with no activity
    - never runs anything as administrator itself: "As administrator" hands the task to admin-task.ps1, where Windows
      asks and the person confirms and answers in an administrator window this page can't type into
#>
param([int]$IdleMinutes = 120, [switch]$NoBrowser, [int]$Port = 0)
$ErrorActionPreference = 'Stop'
$Here = $PSScriptRoot
. (Join-Path $Here 'planner.ps1')            # planner -> llm -> platform
. (Join-Path $Here 'trust.ps1')
. (Join-Path $Here 'notify.ps1')
. (Join-Path $Here 'watch-sources.ps1')
. (Join-Path $Here 'telegram.ps1')
$Plat = Get-KitPlatform
$Log = Join-Path $Here 'logs'; $UiLog = Join-Path $Log 'ui'
New-Item -ItemType Directory -Force $UiLog | Out-Null
$JLog = Join-Path $Log 'journeys.jsonl'
$OllamaUrl = if ($env:OLLAMA_HOST -match '^https?://') { $env:OLLAMA_HOST } else { 'http://127.0.0.1:11434' }

# ---- the installer may still be running -----------------------------------------------------------------
# install-occ.ps1 opens this page as soon as the kit's files are in place, so Telegram can be connected while it
# downloads Ollama, Python and the models. It writes logs\installing.json as it goes; while that says "not finished"
# and its process is alive, nothing here starts or installs those itself (no second copy racing the installer).
function Get-KitInstalling {
    $f = Join-Path $Here 'logs/installing.json'
    if (-not (Test-Path $f)) { return $null }
    try { $st = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return $null }
    if ($st.finished -or -not $st.pid -or -not (Get-Process -Id ([int]$st.pid) -ErrorAction SilentlyContinue)) { return $null }
    $now = @($st.stages | Where-Object { $_.state -eq 'run' } | Select-Object -First 1)
    $left = @($st.stages | Where-Object { -not $_.state -or $_.state -eq 'run' } | ForEach-Object { $_.title })
    [ordered]@{ step = $(if ($now) { [string]$now[0].title } else { '' }); pct = $(if ($now -and $null -ne $now[0].pct) { [int]$now[0].pct } else { $null })
                detail = [string]$st.detail; left = $left }
}

# ---- Ollama: use the running one, or start the kit's copy (on 127.0.0.1 only) ----------------
function Test-Ollama { try { Invoke-RestMethod "$OllamaUrl/api/tags" -TimeoutSec 3 | Out-Null; $true } catch { $false } }
$ollamaProc = $null
function Start-KitOllama {
    if ((Test-Ollama) -or ($script:ollamaProc -and -not $script:ollamaProc.HasExited) -or (Get-KitInstalling)) { return }
    $exe = Find-KitExe 'ollama'
    if (-not $exe) { return }
    $env:OLLAMA_HOST = '127.0.0.1:11434'
    $kitModels = Join-Path $script:KitRoot 'models/ollama'
    if (-not $env:OLLAMA_MODELS -and (Test-Path $kitModels)) { $env:OLLAMA_MODELS = $kitModels }
    if (-not $env:OLLAMA_CONTEXT_LENGTH) { $env:OLLAMA_CONTEXT_LENGTH = '32768' }
    $sp = @{ FilePath = $exe; ArgumentList = 'serve'; PassThru = $true }
    if ($Plat.IsWindows) { $sp.WindowStyle = 'Hidden' } else { $sp.RedirectStandardOutput = (Join-Path $UiLog 'ollama.out'); $sp.RedirectStandardError = (Join-Path $UiLog 'ollama.err') }
    $script:ollamaProc = Start-Process @sp
    for ($i = 0; $i -lt 40 -and -not (Test-Ollama); $i++) { Start-Sleep -Milliseconds 250 }
}
Start-KitOllama              # skipped while the installer runs; started on the first look after it has finished

# ---- journeys (same rules as ask.ps1) ------------------------------------------------------------
function Get-Journeys { Get-KitJourneys $Here }
function Get-Settings {
    $f = Join-Path $Here 'settings.json'
    if (Test-Path $f) { Get-Content $f -Raw | ConvertFrom-Json } else { [pscustomobject]@{} }
}
function Get-TaskView($j, $set) {
    $t = Get-TrustLevel -Journey $j -LogFile $JLog -Settings $set
    [ordered]@{ id = $j.id; title = $j.title; description = $j.description; risk = $j.risk; summary = @($j.summary)
                params = @(@($j.params) | Where-Object { $_ } | ForEach-Object { [ordered]@{ name = $_.name; description = $_.description; required = [bool]$_.required; pattern = $_.pattern; default = $_.default } })
                taught = (Test-TaughtReplay $j); trust = $t.Level; trustLine = $t.Next; streak = $t.Streak
                group = [string]$j.group; technician = ($j.audience -eq 'technician'); blurb = [string]$j.blurb
                template = $(if ($j.learned) { [string]$j.learned.template } else { '' })
                macro = [bool](Get-MacroCommand $j); caveats = @($j.caveats | Where-Object { $_ }) }
}

# ---- runs: each is a child PowerShell running ask.ps1 with a fixed task and values --------------
$runs = @{}
function Start-Run([string]$jid, $values) {
    $id = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + (Get-Random -Maximum 9999)
    $vf = Join-Path $UiLog "$id.values.json"
    [IO.File]::WriteAllText($vf, ($values | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
    $out = Join-Path $UiLog "$id.log"; $err = Join-Path $UiLog "$id.err"; $in = Join-Path $UiLog "$id.in"
    [IO.File]::WriteAllText($in, '')                                     # nothing to type: the page did the approving
    $ask = Join-Path $Here 'ask.ps1'
    $shell = Get-KitShell
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$ask`"", '-Journey', $jid, '-Values', "`"$vf`"", '-Approve', 'none')
    $sp = @{ FilePath = $shell; ArgumentList = ($a -join ' '); PassThru = $true; RedirectStandardOutput = $out; RedirectStandardError = $err; RedirectStandardInput = $in; WorkingDirectory = $Here }
    if ($Plat.IsWindows) { $sp.NoNewWindow = $true }     # output is redirected to the log; no extra console window
    $env:FK_UI = '1'
    $p = Start-Process @sp
    $null = $p.Handle
    $runs[$id] = [pscustomobject]@{ Proc = $p; Out = $out; Err = $err; Journey = $jid; Started = Get-Date }
    $id
}
function Get-RunView([string]$id) {
    $r = $runs[$id]; if (-not $r) { return $null }
    $text = ''
    foreach ($f in $r.Out, $r.Err) { if (Test-Path $f) { $text += (Get-Content $f -Raw -ErrorAction SilentlyContinue) } }
    $text = $text -replace "\x1b\[[0-9;]*[A-Za-z]", ''                    # strip terminal colours
    $lines = @($text -split "`r?`n")
    $result = ($lines | Where-Object { $_ -match '^Result:' } | Select-Object -Last 1)
    [ordered]@{ id = $id; journey = $r.Journey; done = $r.Proc.HasExited; exit = $(if ($r.Proc.HasExited) { $r.Proc.ExitCode } else { $null })
                result = $result; log = (($lines | Select-Object -Last 200) -join "`n") }
}

# ---- the agent: one Python process per request; it talks to the page through files in its run folder ----------
#   request.txt (the words), tasks.json (ready-made tasks it may use), events.jsonl (everything it does: the page's
#   live log), inbox.jsonl (answers and corrections from the page), stop (Stop button), state.json (the result).
$AgentDir = Join-Path $Log 'agent'
$AgentRuns = @{}
$env:FK_OLLAMA = $OllamaUrl
$env:FK_VRAM_GB = [string](Get-VramGB)          # the agent picks its model by this (0 = no graphics card: small models)
function Get-AgentSettings {
    $a = (Get-Settings).agent
    [pscustomobject]@{ model = [string]$a.model
                       approve = $(if ($a.approve -in 'cant_undo', 'changes', 'never') { [string]$a.approve } else { 'cant_undo' })
                       max_steps = $(if ($a.max_steps) { [int]$a.max_steps } else { 30 })
                       context = $(if ($a.context) { [int]$a.context } elseif ((Get-VramGB) -ge 8) { 16384 } else { 8192 }) }   # less to set aside on a CPU
}
# The model the agent will use: settings.json agent.model, else the first installed of its preferred list (same as occ_agent.py).
function Get-AgentModel {
    $s = Get-AgentSettings
    $all = try { @((Invoke-RestMethod "$OllamaUrl/api/tags" -TimeoutSec 3).models) } catch { @() }
    $tags = @($all | ForEach-Object { $_.name -replace ':latest$', '' })
    $cpu = @($script:FkCpuAgentModels | Where-Object { $tags -contains $_ })
    # No graphics card: the agent swaps a big model (over 6.5 GB, even the one in settings) for the first small one
    # installed (occ_agent.py Model). Shown here the same way, so the page names the model that will really run.
    if ((Get-VramGB) -lt 2 -and $cpu.Count) {
        if (-not $s.model) { return $cpu[0] }
        $row = $all | Where-Object { ($_.name -replace ':latest$', '') -eq $s.model } | Select-Object -First 1
        if ($script:FkCpuAgentModels -notcontains $s.model -and $row -and [double]$row.size -gt 6.5e9) { return $cpu[0] }
    }
    if ($s.model) { return $s.model }
    foreach ($m in 'gemma4:12b', 'qwen3-vl:8b-instruct', 'qwen3-vl:8b', 'qwen3-vl:4b-instruct', 'qwen3-vl:4b', 'gemma4:e4b', 'qwen3-vl:2b-instruct', 'qwen3-vl:2b') { if ($tags -contains $m) { return $m } }
    if ($tags) { return (@($tags | Where-Object { $_ -notmatch 'embed' }) + @(''))[0] }
    ''
}
function Get-AgentRunDir([string]$id) {
    if ($id -notmatch '^\d{8}-\d{6}-[a-z0-9-]{1,48}$') { return $null }          # nothing but our own run folders
    $d = Join-Path $AgentDir $id
    if (Test-Path $d -PathType Container) { $d } else { $null }
}
function Quote-Arg([string]$a) {
    if ($a -eq '') { return '""' }
    if ($a -notmatch '[\s"]') { return $a }
    '"' + (($a -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}
function Start-AgentProc([string]$dir, [string[]]$agentArgs) {
    $py = Get-KitPython
    if (-not $py) { throw 'The kit''s Python isn''t installed yet: Setup > Python engine.' }
    $in = Join-Path $dir 'stdin.txt'; [IO.File]::WriteAllText($in, '')
    $a = @('-X', 'utf8', (Join-Path $Here 'agent/occ_agent.py')) + $agentArgs
    $sp = @{ FilePath = $py; ArgumentList = (($a | ForEach-Object { Quote-Arg $_ }) -join ' '); PassThru = $true; WorkingDirectory = $dir
             RedirectStandardOutput = (Join-Path $dir 'stdout.txt'); RedirectStandardError = (Join-Path $dir 'stderr.txt'); RedirectStandardInput = $in }
    if ($Plat.IsWindows) { $sp.NoNewWindow = $true }
    $p = Start-Process @sp
    $null = $p.Handle                                 # keeps ExitCode readable after it ends
    $p
}
function Start-Agent([string]$text, [string]$learnedId, [string]$after, [string]$macroId, $values) {
    $slug = ($text.ToLower() -replace '[^a-z0-9]+', '-').Trim('-')
    if ($slug.Length -gt 40) { $slug = $slug.Substring(0, 40).Trim('-') }
    if (-not $slug) { $slug = 'run' }
    $id = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + $slug
    $dir = Join-Path $AgentDir $id
    New-Item -ItemType Directory -Force $dir | Out-Null
    [IO.File]::WriteAllText((Join-Path $dir 'request.txt'), $text, (New-Object Text.UTF8Encoding($false)))
    $tasks = Join-Path $dir 'tasks.json'; $null = Export-AgentTasks $Here $tasks
    $s = Get-AgentSettings
    $a = @('--ui', 'page', '--run-dir', $dir, '--task-file', (Join-Path $dir 'request.txt'), '--tasks', $tasks, '--ollama', $OllamaUrl,
           '--approve', $s.approve, '--max-steps', [string]$s.max_steps, '--ctx', [string]$s.context)
    if ($s.model) { $a += '--model', $s.model }
    if ($learnedId) {
        $j = Get-Journeys | Where-Object { $_.id -eq $learnedId -and $_.learned } | Select-Object -First 1
        if (-not $j) { throw "There is no saved task '$learnedId'." }
        $a += '--learned', $j.dir
    }
    if ($after) { $ad = Get-AgentRunDir $after; if ($ad) { $a += '--after', $ad } }
    if ($macroId) {
        $j = Get-Journeys | Where-Object { $_.id -eq $macroId -and (Get-MacroCommand $_) } | Select-Object -First 1
        if (-not $j) { throw "There is no recorded task '$macroId'." }
        $vals = [ordered]@{}; if ($values) { foreach ($p in $values.PSObject.Properties) { $vals[$p.Name] = [string]$p.Value } }
        $pf = Join-Path $dir 'params.json'
        [IO.File]::WriteAllText($pf, (ConvertTo-Json -InputObject $vals -Compress), (New-Object Text.UTF8Encoding($false)))
        $a += '--macro', $j.dir, '--params', "@$pf", '--log-journey'
        if (-not (Test-PolicyTask 'figure-it-out')) { $a += '--unattended' }       # agent switched off: replay only, no taking over
    }
    $AgentRuns[$id] = Start-AgentProc $dir $a
    $id
}
function Test-AgentAlive([string]$dir, $p) {
    if ($p) { return -not $p.HasExited }
    $hb = Join-Path $dir 'heartbeat'                   # a run from before this window started: alive if it beat lately
    (Test-Path $hb) -and ((Get-Date) - (Get-Item $hb).LastWriteTime).TotalSeconds -lt 12
}
function Read-Shared([string]$f) {
    # The agent may be writing the file right now: open it shared, never locked.
    $fs = New-Object IO.FileStream($f, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try { (New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)).ReadToEnd() } finally { $fs.Close() }
}
function Get-AgentEvents([string]$id, [int]$since) {
    $dir = Get-AgentRunDir $id
    if (-not $dir) { return [ordered]@{ ok = $false; message = 'No such run.' } }
    $f = Join-Path $dir 'events.jsonl'
    $lines = if (Test-Path $f) { @((Read-Shared $f) -split "`n" | Where-Object { $_.Trim() }) } else { @() }
    $new = @($lines | Select-Object -Skip $since -First 300 | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } })
    $ended = [bool]($lines | Where-Object { $_ -match '"kind":\s*"end"' } | Select-Object -First 1)
    $p = $AgentRuns[$id]
    $alive = [bool](Test-AgentAlive $dir $p)
    $crash = $null
    if (-not $alive -and -not $ended) {
        # It stopped without saying goodbye: show the last thing it printed, so the reason is visible.
        $tail = foreach ($n in 'stderr.txt', 'stdout.txt') { $x = Join-Path $dir $n; if (Test-Path $x) { (Read-Shared $x) -split "`r?`n" | Where-Object { $_ } | Select-Object -Last 25 } }
        $crash = [ordered]@{ exit = $(if ($p) { $p.ExitCode } else { $null }); output = (@($tail) -join "`n") }
    }
    $saving = $AgentRuns["$id.save"]
    [ordered]@{ ok = $true; id = $id; total = $lines.Count; events = $new; alive = $alive; ended = $ended; crash = $crash
                saving = [bool]($saving -and -not $saving.HasExited)
                request = $(if (Test-Path (Join-Path $dir 'request.txt')) { Read-Shared (Join-Path $dir 'request.txt') } else { '' }) }
}
function Get-AgentRunList {
    if (-not (Test-Path $AgentDir)) { return @() }
    @(Get-ChildItem $AgentDir -Directory | Where-Object { Get-AgentRunDir $_.Name } | Sort-Object Name -Descending | Select-Object -First 30 | ForEach-Object {
        $st = $null; $sf = Join-Path $_.FullName 'state.json'
        if (Test-Path $sf) { $st = try { Read-Shared $sf | ConvertFrom-Json } catch { $null } }
        $p = $AgentRuns[$_.Name]
        $req = Join-Path $_.FullName 'request.txt'
        [ordered]@{ id = $_.Name; request = $(if (Test-Path $req) { Read-Shared $req } else { $_.Name.Substring(16) })
                    outcome = $(if (Test-AgentAlive $_.FullName $p) { 'running' } elseif ($st) { [string]$st.outcome } else { 'crashed' })
                    answer = $(if ($st) { ([string]$st.answer).Substring(0, [math]::Min(160, ([string]$st.answer).Length)) } else { '' })
                    when = $_.Name.Substring(0, 15) }
    })
}

# Some steps ask questions in a terminal (setup, Microsoft sign-in), so they open one: Windows console, macOS Terminal,
# or the first Linux terminal found. The command is written to a script file, so nothing is re-quoted by a shell.
function Start-Terminal([string]$cmd, [string]$tag) {
    $script = Join-Path $UiLog ("$tag-" + (Get-Random) + ".ps1")
    [IO.File]::WriteAllText($script, $cmd + "`nRead-Host 'Done - press Enter to close'", (New-Object Text.UTF8Encoding($true)))
    $shell = Get-KitShell
    if ($Plat.IsWindows) { Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$script`"" -WorkingDirectory $Here; return 'opened' }
    if ($Plat.OS -eq 'macos') { & osascript -e "tell application `"Terminal`" to do script `"'$shell' -NoProfile -File '$script'`"" | Out-Null; return 'opened' }
    foreach ($term in 'x-terminal-emulator', 'gnome-terminal', 'konsole', 'xfce4-terminal', 'xterm') {
        if (Get-Command $term -ErrorAction SilentlyContinue) {
            if ($term -eq 'gnome-terminal') { Start-Process $term -ArgumentList "-- `"$shell`" -NoProfile -File `"$script`"" } else { Start-Process $term -ArgumentList "-e `"$shell`" -NoProfile -File `"$script`"" }
            return 'opened'
        }
    }
    "no terminal found; run: $shell -File $script"
}
$q = { param($s) "'" + ($s -replace "'", "''") + "'" }

# ---- updates (update.ps1 does the work; the page only asks and shows) -------------------------------------
$UpdateCache = Join-Path $Log 'update.json'
$script:UpdateProc = $null
function Get-UpdateView {
    $pol = Get-KitPolicy
    $u = (Get-Settings).updates
    $auto = -not ($u -and $u.PSObject.Properties['auto'] -and $u.auto -eq $false)
    $chk = -not ($u -and $u.PSObject.Properties['check'] -and $u.check -eq $false)
    $verFile = Join-Path $KitRoot 'VERSION'
    $local = if (Test-Path $verFile) { (Get-Content $verFile -TotalCount 1).Trim() } else { '' }
    if ($pol.PSObject.Properties['updates'] -and -not $pol.updates) { return [ordered]@{ ok = $true; disabled = $true; local = $local; message = 'Updates are switched off by your organization''s policy.' } }
    $c = $null; if (Test-Path $UpdateCache) { try { $c = Get-Content $UpdateCache -Raw -Encoding UTF8 | ConvertFrom-Json } catch { } }
    $stale = -not $c -or -not $c.checked -or [string]$c.local -ne $local -or ((Get-Date) - [datetime]$c.checked).TotalHours -ge 20
    $busy = $script:UpdateProc -and -not $script:UpdateProc.HasExited
    if ($chk -and $stale -and -not $busy) {      # ask in the background (a hidden window), so the page never waits on the internet
        $sp = @{ FilePath = (Get-KitShell); ArgumentList = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Here 'update.ps1')`" -Check"; PassThru = $true }
        if ($Plat.IsWindows) { $sp.WindowStyle = 'Hidden' }
        $script:UpdateProc = Start-Process @sp
        $busy = $true
    }
    [ordered]@{ ok = $true; local = $local; remote = $(if ($c) { [string]$c.remote } else { '' }); newer = [bool]($c -and $c.newer -and [string]$c.local -eq $local)
                checking = [bool]$busy; checked = $(if ($c) { [string]$c.checked } else { '' }); page = $(if ($c -and $c.page) { [string]$c.page } else { 'https://github.com/q-killer/OCC' })
                message = $(if ($c -and -not $c.ok) { [string]$c.message } else { '' }); auto = $auto; check = $chk
                channel = $(if ($u -and [string]$u.channel -eq 'release') { 'release' } else { 'main' })
                last = $(try { $n = Get-Content (Join-Path $Log 'update-notice.json') -Raw -Encoding UTF8 | ConvertFrom-Json; [ordered]@{ when = [string]$n.when; outcome = [string]$n.outcome; message = [string]$n.message } } catch { $null }) }
}

# ---- setup wizard: the add-ons it can install, and the desktop shortcut ---------------------------------------
$KitRoot = Split-Path $Here -Parent
$ps1 = { param($rel, $a = '') "& '$((Join-Path $KitRoot $rel) -replace "'", "''")' $a" }
$script:SetupStarted = @{}      # setup id -> when its window was opened (Settings shows "setting up" until it's there)
$SetupActions = [ordered]@{
    engine     = @{ Title = 'the kit''s Python'; Cmd = $(if ($Plat.IsWindows) { & $ps1 'openadapt/setup-openadapt.ps1' } else { & $ps1 'setup-platform.ps1' '-OpenAdapt' }) }
    model      = @{ Title = 'the model engine'; Cmd = @"
`$o = Join-Path '$($KitRoot -replace "'", "''")' 'models/ollama'
if (Test-Path `$o) { `$env:OLLAMA_MODELS = `$o }
`$env:OLLAMA_HOST = '127.0.0.1:11434'          # this computer only
`$env:OLLAMA_CONTEXT_LENGTH = '32768'
. '$((Join-Path $Here 'platform.ps1') -replace "'", "''")'
`$exe = Find-KitExe 'ollama'; if (-not `$exe) { `$exe = (Get-Command ollama -ErrorAction SilentlyContinue).Source }
if (-not `$exe) { Write-Host 'Ollama is not on the stick or this computer: run setup-platform.ps1 first.' -ForegroundColor Red; return }
Write-Host "Starting the model engine (`$exe). Keep this window open while you use Open Cruise Control." -ForegroundColor Cyan
& `$exe serve
"@ }
    pagewatch  = @{ Title = 'web page watching (changedetection.io)'; Cmd = (& $ps1 'tools/changedetection/setup-changedetection.ps1') }
    demo       = @{ Title = 'the game demo'; Cmd = (& $ps1 'tools/demo/setup-demo.ps1') }
    cad        = @{ Title = 'part design (CadQuery)'; Cmd = (& $ps1 'tools/cad/setup-cad.ps1') }
    sigcheck   = @{ Title = 'Microsoft Sigcheck'; Cmd = (& $ps1 'setup-platform.ps1' '-Only sigcheck'); Windows = $true }
    agent      = @{ Title = 'a model that can see the screen'; Cmd = (& $ps1 'tools/agent/setup-agent.ps1'); Windows = $true }
    whisper    = @{ Title = 'better listening (Whisper)'; Cmd = (& $ps1 'tools/voice/setup-whisper.ps1'); Windows = $true }
}
function Test-KitPyPackage([string]$Name) {
    $py = Get-KitPython; if (-not $py) { return $false }
    $root = Split-Path $py -Parent
    @((Join-Path $root "Lib/site-packages/$Name"), (Join-Path (Split-Path $root -Parent) "lib/python3*/site-packages/$Name")) |
        ForEach-Object { if (Test-Path $_) { $true } } | Select-Object -First 1
}
function Get-AddonStatus {
    $pw = Test-Path (Join-Path $KitRoot 'tools/changedetection/site-packages/changedetectionio')
    [ordered]@{ id = 'pagewatch'; title = 'Web page watching'; ok = $pw; size = '290 MB'
                detail = 'Better page reading for "Tell me when a web page changes" (changedetection.io). Without it, a simple check is used.' }
    $ski = [bool](Get-ChildItem (Join-Path $KitRoot 'bin/windows-x64/skifree') -Recurse -Filter '.verified' -Force -ErrorAction SilentlyContinue)
    [ordered]@{ id = 'demo'; title = 'Game demo'; ok = $(if ($Plat.IsWindows) { $ski } else { [bool](Test-KitPyPackage 'playwright') }); size = '1 MB'
                detail = 'Minesweeper, Solitaire and the original SkiFree, played with the mouse and keyboard. Shows people what it can do.' }
    [ordered]@{ id = 'cad'; title = 'Part design'; ok = [bool](Test-KitPyPackage 'cadquery'); size = '400 MB'
                detail = 'Describe a part, get a 3D-printable STL and a STEP file for CAD (CadQuery).' }
    if ($Plat.IsWindows) {
        $vm = Get-AgentModel
        # A qwen3-vl that thinks at length before every answer counts as missing: Add it fetches its -instruct edition.
        $thinker = $vm -match '^qwen3-vl:' -and $vm -notmatch 'instruct'
        [ordered]@{ id = 'agent'; title = 'A model that sees the screen'; ok = [bool]($vm -match 'vl|gemma|llava|vision' -and -not $thinker); size = '2-6 GB model'
                    detail = $(if ($thinker) { "The agent uses $vm, which thinks at length before each answer (minutes on a processor). Add it fetches its -instruct edition: the same size, straight answers. " } elseif ($vm) { "The agent uses $vm. " } else { '' }) + 'Seeing, clicking and typing are built into Windows (nothing to install); a model that can look at pictures makes the agent much better at screens, Citrix included.' }
        [ordered]@{ id = 'whisper'; title = 'Better listening (Whisper)'; ok = (Test-Path (Join-Path $KitRoot 'tools/voice/whisper/whisper.json')); size = '150 MB'
                    detail = 'whisper.cpp and an English model, offline: understands spoken requests much better than the Windows recognizer.' }
        [ordered]@{ id = 'sigcheck'; title = 'Signature checks'; ok = [bool](Find-KitExe 'sigcheck64'); size = '2 MB'
                    detail = "Microsoft's Sigcheck, for listing what on the stick is signed (for IT)." }
    }
}
function Get-ShortcutPath {
    if ($Plat.IsWindows) { return Join-Path ([Environment]::GetFolderPath('Desktop')) 'Open Cruise Control.lnk' }
    if ($Plat.OS -eq 'linux') { return Join-Path $HOME '.local/share/applications/open-cruise-control.desktop' }
    $null
}
function Test-KitShortcut {
    $f = Get-ShortcutPath
    if (-not $f) { return [ordered]@{ can = $false; ok = $false; detail = 'On a Mac, drag Open-Cruise-Control.command into the Dock.' } }
    $ok = $false; $target = ''
    if (Test-Path $f) {
        if ($Plat.IsWindows) { $target = (New-Object -ComObject WScript.Shell).CreateShortcut($f).TargetPath; $ok = $target -eq (Join-Path $KitRoot 'Open-Cruise-Control.bat') }
        else { $ok = (Get-Content $f -Raw) -match [regex]::Escape($KitRoot) }
    }
    $other = if ($target -and (Test-Path $target)) { "The icon opens another copy ($(Split-Path $target -Parent)). Add it to open this one ($KitRoot) instead." }
             else { 'There is an icon, but it points at a folder that is gone (moved, or a USB stick with a new drive letter). Add it again.' }
    [ordered]@{ can = $true; ok = [bool]$ok; detail = $(if ($ok) { "On your desktop / app menu: $f" } elseif (Test-Path $f) { $other } else { 'Adds an Open Cruise Control icon, so you can start it without opening this folder.' }) }
}
function New-KitShortcut {
    $f = Get-ShortcutPath
    if (-not $f) { return [ordered]@{ ok = $false; message = 'On a Mac, drag Open-Cruise-Control.command into the Dock.' } }
    if ($Plat.IsWindows) {
        $l = (New-Object -ComObject WScript.Shell).CreateShortcut($f)
        $l.TargetPath = Join-Path $KitRoot 'Open-Cruise-Control.bat'; $l.WorkingDirectory = $KitRoot
        $l.IconLocation = (Join-Path $KitRoot 'assets\occ.ico') + ',0'; $l.WindowStyle = 7; $l.Description = 'Open Cruise Control'
        $l.Save()
    } else {
        New-Item -ItemType Directory -Force (Split-Path $f) | Out-Null
        $d = "[Desktop Entry]`nType=Application`nName=Open Cruise Control`nComment=Automate the things you do on this computer`nExec=`"$(Join-Path $KitRoot 'Open-Cruise-Control.sh')`"`nIcon=$(Join-Path $KitRoot 'assets/occ.svg')`nTerminal=false`nCategories=Utility;`n"
        [IO.File]::WriteAllText($f, $d); & chmod +x $f 2>$null
    }
    [ordered]@{ ok = $true; message = "Done: $f" }
}
# ---- recording a task: hands.ps1 -Record watches what you do (clicks, shortcuts, and what each field holds when you
#      leave it: never your keystrokes); the model drafts a description; you correct it and save it as a task.
$RecDir = Join-Path $Log 'recordings'
$Recs = @{}
function Get-RecDir([string]$id) {
    if ($id -notmatch '^\d{8}-\d{6}$') { return $null }
    $d = Join-Path $RecDir $id
    if (Test-Path $d -PathType Container) { $d } else { $null }
}
function Start-Recording {
    if (-not $Plat.IsWindows) { throw 'Recording works on Windows.' }
    if (-not (Test-PolicyTask 'record')) { throw 'Your organization has switched off recording (policy.json).' }
    if ($Recs.Values | Where-Object { $_.Rec -and -not $_.Rec.HasExited }) { throw 'A recording is already running.' }
    $id = Get-Date -Format 'yyyyMMdd-HHmmss'
    $dir = Join-Path $RecDir $id
    New-Item -ItemType Directory -Force $dir | Out-Null
    $hands = Join-Path $Here 'hands.ps1'
    $sp = @{ FilePath = (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'); PassThru = $true; WindowStyle = 'Hidden'
             ArgumentList = "-NoProfile -ExecutionPolicy Bypass -File `"$hands`" -Record -Out `"$dir`""
             RedirectStandardError = (Join-Path $dir 'record.err'); RedirectStandardOutput = (Join-Path $dir 'record.out') }
    $sp.Remove('WindowStyle'); $sp.NoNewWindow = $true                   # output is redirected: no window either way
    $p = Start-Process @sp; $null = $p.Handle
    $Recs[$id] = @{ Rec = $p; Draft = $null }
    $id
}
function Get-RecordingView([string]$id) {
    $dir = Get-RecDir $id
    if (-not $dir) { return [ordered]@{ ok = $false; message = 'No such recording.' } }
    $r = $Recs[$id]
    $f = Join-Path $dir 'steps.jsonl'
    $steps = if (Test-Path $f) { @((Read-Shared $f) -split "`n" | Where-Object { $_.Trim() } | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } }) } else { @() }
    $draft = $null; $df = Join-Path $dir 'draft.json'
    if (Test-Path $df) { $draft = try { Read-Shared $df | ConvertFrom-Json } catch { $null } }
    $err = Join-Path $dir 'record.err'
    [ordered]@{ ok = $true; id = $id; steps = $steps
                recording = [bool]($r -and $r.Rec -and -not $r.Rec.HasExited)
                stopped = (Test-Path (Join-Path $dir 'macro.json'))
                drafting = [bool]($r -and $r.Draft -and -not $r.Draft.HasExited)
                draft = $draft
                error = $(if ((Test-Path $err) -and (Get-Item $err).Length) { (Read-Shared $err) -split "`r?`n" | Where-Object { $_ } | Select-Object -Last 6 | Out-String } else { '' }) }
}
function Stop-Recording([string]$id) {
    $dir = Get-RecDir $id
    if (-not $dir) { return [ordered]@{ ok = $false; message = 'No such recording.' } }
    [IO.File]::WriteAllText((Join-Path $dir 'stop'), 'stop')
    $r = $Recs[$id]
    for ($i = 0; $i -lt 40 -and -not (Test-Path (Join-Path $dir 'macro.json')); $i++) { Start-Sleep -Milliseconds 250 }
    if (-not (Test-Path (Join-Path $dir 'macro.json'))) { return [ordered]@{ ok = $false; message = 'The recorder did not finish: see record.err in ' + $dir } }
    if (-not $r) { $r = @{ Rec = $null; Draft = $null }; $Recs[$id] = $r }
    $m = try { Select-Model -Role planner -Url $OllamaUrl } catch { '' }
    if (Test-Ollama) { $r.Draft = Start-AgentProc $dir @('--draft-macro', $dir, '--ollama', $OllamaUrl, '--model', $m) }
    else { [IO.File]::WriteAllText((Join-Path $dir 'draft.json'), '{"title":"Recorded task","describe":"","caveats":[],"keywords":[],"params":[],"error":"The model engine is not running, so write the description yourself."}') }
    [ordered]@{ ok = $true }
}
# Save a reviewed recording as a task: journeys\macro-<name>\ (journey.json + macro.json + the pictures it uses).
function Save-RecordedTask($in) {
    $dir = Get-RecDir ([string]$in.id)
    if (-not $dir -or -not (Test-Path (Join-Path $dir 'macro.json'))) { return [ordered]@{ ok = $false; message = 'Stop the recording first.' } }
    $title = ([string]$in.title).Trim()
    if ($title.Length -lt 3) { return [ordered]@{ ok = $false; message = 'Give it a name, e.g. "Send the weekly quote".' } }
    $macro = Get-Content (Join-Path $dir 'macro.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $steps = @($macro.steps)
    if ($in.keep) { $keep = @($in.keep | ForEach-Object { [int]$_ }); $steps = @(for ($i = 0; $i -lt $steps.Count; $i++) { if ($keep -contains ($i + 1)) { $steps[$i] } }) }
    if (-not $steps.Count) { return [ordered]@{ ok = $false; message = 'There are no steps to save.' } }
    $params = @()
    foreach ($p in @($in.params) | Where-Object { $_ -and $_.name }) {
        $name = ([string]$p.name).ToLower() -replace '[^a-z0-9_]', ''
        if ($name -notmatch '^[a-z][a-z0-9_]{0,19}$') { return [ordered]@{ ok = $false; message = "'$($p.name)' can't be a setting name: use letters, digits and _." } }
        $st = $steps | Where-Object { $_.n -eq [int]$p.step } | Select-Object -First 1
        if (-not $st -or $st.do -ne 'type') { continue }
        $params += [ordered]@{ name = $name; description = $(if ($p.description) { [string]$p.description } else { $name }); required = $false; default = [string]$st.text }
        $st.text = "{$name}"
    }
    $slug = ($title.ToLower() -replace '[^a-z0-9]+', '-').Trim('-'); if ($slug.Length -gt 40) { $slug = $slug.Substring(0, 40).Trim('-') }
    $jd = Join-Path $Here "journeys\macro-$slug"; $k = 2
    while (Test-Path $jd) { $jd = Join-Path $Here "journeys\macro-$slug-$k"; $k++ }
    New-Item -ItemType Directory -Force (Join-Path $jd 'crops') | Out-Null
    foreach ($st in $steps) {
        $st.PSObject.Properties.Remove('n'); $st.PSObject.Properties.Remove('at')
        if ($st.target -and $st.target.image -and (Test-Path ([string]$st.target.image))) {
            $leaf = Split-Path ([string]$st.target.image) -Leaf
            Copy-Item ([string]$st.target.image) (Join-Path (Join-Path $jd 'crops') $leaf) -Force
            $st.target.image = "crops/$leaf"
        } elseif ($st.target -and $st.target.PSObject.Properties['image']) { $st.target.PSObject.Properties.Remove('image') }
    }
    $macro.steps = $steps
    $risk = if ([string]$in.risk -in 'read', 'reversible', 'irreversible') { [string]$in.risk } else { 'reversible' }
    $describe = ([string]$in.describe).Trim()
    $j = [ordered]@{ id = (Split-Path $jd -Leaf); title = $title
                     blurb = (($describe -split '(?<=\.)\s')[0]); description = $describe
                     caveats = @(@($in.caveats) | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
                     keywords = @(@($in.keywords) | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
                     risk = $risk; platforms = @('windows'); group = 'recorded'
                     summary = @($steps | Select-Object -First 8 | ForEach-Object { if ($_.do -eq 'type') { "type '$($_.text)'" } elseif ($_.do -eq 'key') { "press $($_.keys)" } else { "$($_.do) $(if ($_.target.name) { $_.target.name } elseif ($_.target.anchor) { 'next to ' + $_.target.anchor.name })" } })
                     params = $params; commands = @([ordered]@{ macro = 'macro.json' })
                     recorded = [ordered]@{ date = (Get-Date).ToString('yyyy-MM-dd'); computer = $env:COMPUTERNAME; from = (Split-Path $dir -Leaf) } }
    $u = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $jd 'macro.json'), ($macro | ConvertTo-Json -Depth 12), $u)
    [IO.File]::WriteAllText((Join-Path $jd 'journey.json'), ($j | ConvertTo-Json -Depth 8), $u)
    [ordered]@{ ok = $true; id = $j.id; message = "Saved as a task: `"$title`". It starts in watch mode: you see each run until it has earned trust." }
}

# ---- the message watcher (watch.ps1): runs on its own, so it keeps working when this page is closed -------
$WatchStatus = Join-Path $Log 'watch-status.json'
$InboxLog = Join-Path $Log 'inbox.jsonl'
function Get-WatchView {
    $st = if (Test-Path $WatchStatus) { Get-Content $WatchStatus -Raw | ConvertFrom-Json } else { $null }
    $alive = $st -and -not $st.stopped -and (Get-Process -Id $st.pid -ErrorAction SilentlyContinue)
    $cfgFile = Join-Path $Here 'watch.json'
    $cfg = if (Test-Path $cfgFile) { Get-Content $cfgFile -Raw | ConvertFrom-Json } else { $null }
    $srcs = @(); if ($cfg) { $srcs = @($cfg.sources | Where-Object { $_.enabled -ne $false } | ForEach-Object { if ($_.name) { $_.name } else { $_.type } }) }
    [ordered]@{ running = [bool]$alive; dryRun = [bool]($st -and $st.dryRun); configured = [bool]$cfg
                sources = $srcs
                rules = $(if ($cfg) { @($cfg.rules).Count } else { 0 })
                status = $(if ($st) { $st.sources } else { $null }); handled = $(if ($st) { $st.handled } else { 0 }); ran = $(if ($st) { $st.ran } else { 0 })
                notify = @(Get-NotifyTargets | ForEach-Object { ($_ -replace '://.*$', '') }) ; ms365 = [bool](Get-Ms365Entry) }
}
# ---- away mode (away.ps1 does the work; the page starts/stops it, shows it, and can answer its choices) ------------
$AwayDir = $script:AwayDir
$RiskPhrase = 'I ACCEPT THE RISK'
function Read-AwayJson([string]$Name) { $f = Join-Path $AwayDir $Name; if (Test-Path $f) { try { Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null } } }
function Get-AwayView {
    $st = Get-AwayState
    $alive = [bool]($st.on -and $st.pid -and (Get-Process -Id $st.pid -ErrorAction SilentlyContinue) -and (Test-AwayOn))
    $S = Get-AwaySettings
    $tg = Read-AwayJson 'tg.json'; $dec = Read-AwayJson 'decisions.json'
    $pending = @(); if ($dec) { $pending = @($dec.PSObject.Properties.Value | Where-Object { $_.status -eq 'pending' } | ForEach-Object {
        [ordered]@{ id = $_.id; title = $_.title; summary = $_.summary; important = [bool]$_.important; created = $_.created
                    options = @(@($_.options) | ForEach-Object { [ordered]@{ letter = $_.letter; label = $_.label; suggested = [bool]$_.suggested } }) } }) }
    $jf = Join-Path $AwayDir 'journal.jsonl'
    $recent = @(Get-Content $jf -Tail 15 -Encoding UTF8 -ErrorAction SilentlyContinue | ForEach-Object { try { $e = $_ | ConvertFrom-Json; [ordered]@{ time = (Format-AwayTime $e.time); kind = $e.kind; text = $e.text } } catch { } })
    [array]::Reverse($recent)
    $chain = Test-AwayJournal
    # [IO.File], not Get-Content: in Windows PowerShell 5.1 Get-Content's text carries PSPath/PSDrive/PSProvider, and
    # ConvertTo-Json -Depth 8 walks those whole object trees, for good: /api/away hung the page (2026-12-14).
    $brief = if ($st.lastBriefing -and (Test-Path $st.lastBriefing)) { [IO.File]::ReadAllText($st.lastBriefing, [Text.Encoding]::UTF8) } else { '' }
    [ordered]@{ on = $alive; since = (Format-AwayTime $st.since); telegram = [bool](Get-TgConfig); paired = [bool]($tg -and $tg.user_id); pairedAs = $(if ($tg) { [string]$tg.username } else { '' })
                settings = [ordered]@{ directives = $S.directives; mention = $S.mention; important_senders = @($S.important_senders); share_text = [bool]$S.share_text
                                       send_as_me = [bool]$S.CanSendAsMe; risk_accepted = (Format-AwayTime $S.risk_accepted); reply_footer = $S.reply_footer
                                       decision_minutes = $S.decision_minutes; end_on_return = [bool]$S.end_on_return }
                pending = $pending; recent = $recent; chain = [ordered]@{ ok = $chain.ok; count = $chain.count }; briefing = $brief
                riskPhrase = $RiskPhrase; unattended = [bool](Get-KitPolicy).unattended }
}
function Save-AwaySettings([hashtable]$Change) {
    $f = Join-Path $Here 'settings.json'
    $all = if (Test-Path $f) { Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{} }
    $cur = if ($all.away) { $all.away } else { [pscustomobject]@{} }
    foreach ($k in $Change.Keys) { $cur | Add-Member -NotePropertyName $k -NotePropertyValue $Change[$k] -Force }
    $all | Add-Member -NotePropertyName away -NotePropertyValue $cur -Force
    [IO.File]::WriteAllText($f, ($all | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding($false)))
}

# ---- Telegram connect: shared by /api/telegram/check and /api/telegram/confirm ----
# Reads the waiting attempt and the bot's new messages. .done holds the answer when nothing more can happen this round.
function Get-TgConnectState {
    $f = Join-Path $AwayDir 'tg-connect.json'
    $st = [ordered]@{ done = $null; file = $f; p = $null; ups = @(); tg = $null; cfg = $null }
    if (-not (Test-Path $f)) { $st.done = [ordered]@{ ok = $false; done = $false; message = 'Nothing is waiting to connect. Start again.' }; return $st }
    $p = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not ($p.PSObject.Properties.Name -contains 'bad')) { $p | Add-Member -NotePropertyName bad -NotePropertyValue @() }
    $st.p = $p
    if ((Get-Date) -gt [datetime]$p.expires) {
        Remove-Item $f, (Join-Path $AwayDir 'tg-candidate.json') -Force -ErrorAction SilentlyContinue
        $st.done = [ordered]@{ ok = $false; done = $false; message = 'That code ran out (20 minutes). Start again for a new one.' }; return $st
    }
    $tgf = Join-Path $AwayDir 'tg.json'
    $st.tg = if (Test-Path $tgf) { Get-Content $tgf -Raw -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{ offset = 0; user_id = $null; username = '' } }
    $st.cfg = Get-TgConfig
    # Away mode may have read the /start message first (it reads the same bot): then it has already paired.
    if ($st.cfg -and $st.cfg.Token -eq $p.token -and $st.tg.user_id -and -not (Test-Path (Join-Path $AwayDir 'pair.json'))) {
        Remove-Item $f, (Join-Path $AwayDir 'tg-candidate.json') -Force -ErrorAction SilentlyContinue
        $st.done = [ordered]@{ ok = $true; done = $true; message = "Connected: @$($st.tg.username) gets notices and answers away mode." }; return $st
    }
    $off = if ($st.cfg -and $st.cfg.Token -eq $p.token) { [long]$st.tg.offset } else { 0 }
    try { $st.ups = @(Invoke-TgWith $p.token 'getUpdates' ([ordered]@{ offset = $off; timeout = 0; allowed_updates = @('message') }) 15) }
    catch { $m = $_.Exception.Message; $st.done = [ordered]@{ ok = $false; done = $false; fatal = [bool]($m -match 'know that bot token'); message = $m } }
    $st
}
# Everyone who messaged the bot privately during this attempt: newest message per person. Away mode, when it is
# running, reads the bot first and leaves its senders in tg-candidate.json.
function Get-TgCandidates($st) {
    $since = try { [datetime]$st.p.started } catch { [datetime]::MinValue }
    $msgs = @($st.ups | Where-Object { $_.message -and $_.message.chat.type -eq 'private' -and $_.message.from -and -not $_.message.from.is_bot } | ForEach-Object { $_.message })
    $cf = Join-Path $AwayDir 'tg-candidate.json'
    if (Test-Path $cf) { try { $c = Get-Content $cf -Raw -Encoding UTF8 | ConvertFrom-Json; if ([string]$c.code -eq [string]$st.p.code) { $msgs += @($c.messages) } } catch { } }
    $msgs = @($msgs | Where-Object { [DateTimeOffset]::FromUnixTimeSeconds([long]$_.date).LocalDateTime -ge $since.AddSeconds(-5) })
    $msgs | Group-Object { [string]$_.from.id } | ForEach-Object {
        $m = $_.Group | Sort-Object { [long]$_.date } | Select-Object -Last 1
        $name = (@([string]$m.from.first_name, [string]$m.from.last_name) | Where-Object { $_ }) -join ' '
        [pscustomobject]@{ id = [string]$m.from.id; name = $name; username = [string]$m.from.username; msg = $m }
    } | Select-Object -First 3
}
# Pairs the bot with the person who sent $msg: saves the chat, marks the bot's messages read, says hello.
function Complete-TgConnect($p, $msg, $ups) {
    $from = $msg.from
    Set-TgConfig $p.token ([string]$msg.chat.id)
    $tgf = Join-Path $AwayDir 'tg.json'
    $last = if (@($ups).Count) { [long]((@($ups) | Measure-Object -Property update_id -Maximum).Maximum) + 1 } else { 0 }
    if ($last) { try { $null = Invoke-TgWith $p.token 'getUpdates' ([ordered]@{ offset = $last; timeout = 0 }) 15 } catch { } }   # mark read: the code can't be used again
    elseif (Test-Path $tgf) { try { $last = [long](Get-Content $tgf -Raw -Encoding UTF8 | ConvertFrom-Json).offset } catch { } }
    $tg = [ordered]@{ offset = $last; user_id = [long]$from.id; username = [string]$from.username }
    [IO.File]::WriteAllText($tgf, ($tg | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
    Remove-Item (Join-Path $AwayDir 'tg-connect.json'), (Join-Path $AwayDir 'pair.json'), (Join-Path $AwayDir 'tg-candidate.json') -Force -ErrorAction SilentlyContinue
    $who = if ($from.username) { "@$($from.username)" } else { [string]$from.first_name }
    try { $null = Invoke-TgWith $p.token 'sendMessage' ([ordered]@{ chat_id = $msg.chat.id; text = "Connected to Open Cruise Control on $env:COMPUTERNAME. Notices come here, and in away mode only you ($who) can answer." }) 15 } catch { }
    [ordered]@{ ok = $true; done = $true; message = "Connected: $who gets notices and answers away mode. A hello is on its way to Telegram." }
}

function Get-InboxItems {
    if (-not (Test-Path $InboxLog)) { return @() }
    $latest = [ordered]@{}
    foreach ($l in Get-Content $InboxLog -Encoding UTF8) {
        $e = try { $l | ConvertFrom-Json } catch { $null }
        if (-not $e) { continue }
        if ($latest.Contains($e.id)) { foreach ($p in $e.PSObject.Properties) { $latest[$e.id] | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value -Force } }
        else { $latest[$e.id] = $e }
    }
    @($latest.Values | Where-Object { $_.status -eq 'waiting' } | Sort-Object { ConvertTo-KitTime $_.time } -Descending)
}
function Set-InboxStatus([string]$id, [string]$status) {
    Add-Content -Path $InboxLog -Value ([ordered]@{ id = $id; status = $status; changed = (Get-Date).ToString('o') } | ConvertTo-Json -Compress) -Encoding UTF8
}

# ---- tiny HTTP server ------------------------------------------------------------------------------------
$listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
$listener.Start()
$Port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
$bytes = New-Object byte[] 24; [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
$Token = -join ($bytes | ForEach-Object { $_.ToString('x2') })
$Url = "http://127.0.0.1:$Port/?t=$Token"
$okHosts = @("127.0.0.1:$Port", "localhost:$Port")
$Page = (Get-Content (Join-Path $Here 'frontdoor.html') -Raw -Encoding UTF8).Replace('/*__QR_JS__*/', (Get-Content (Join-Path $Here 'qr.js') -Raw -Encoding UTF8))   # the QR code maker, inline (the page loads no scripts)

function Read-Request($stream) {
    $buf = New-Object System.IO.MemoryStream; $one = New-Object byte[] 1; $tail = 0
    while ($buf.Length -lt 65536) {                                   # headers, byte by byte up to CRLFCRLF
        if ($stream.Read($one, 0, 1) -le 0) { return $null }
        $buf.WriteByte($one[0])
        $tail = (($tail -shl 8) -bor $one[0]) -band 0xFFFFFFFF
        if ($tail -eq 0x0D0A0D0A) { break }
    }
    $head = [Text.Encoding]::ASCII.GetString($buf.ToArray()) -split "`r`n"
    $m, $path, $null = $head[0] -split ' '
    $h = @{}; foreach ($l in $head[1..($head.Count - 1)]) { if ($l -match '^([^:]+):\s*(.*)$') { $h[$Matches[1].ToLower()] = $Matches[2] } }
    $body = ''
    $len = [int]$h['content-length']
    if ($len -gt 0 -and $len -lt 1MB) {
        $b = New-Object byte[] $len; $got = 0
        while ($got -lt $len) { $n = $stream.Read($b, $got, $len - $got); if ($n -le 0) { break }; $got += $n }
        $body = [Text.Encoding]::UTF8.GetString($b, 0, $got)
    }
    [pscustomobject]@{ Method = $m; Path = $path; Headers = $h; Body = $body }
}
function Send-Response($stream, [int]$code, [string]$type, [string]$text) {
    $b = [Text.Encoding]::UTF8.GetBytes($text)
    $reason = @{ 200 = 'OK'; 400 = 'Bad Request'; 403 = 'Forbidden'; 404 = 'Not Found'; 500 = 'Error' }[$code]
    $hdr = "HTTP/1.1 $code $reason`r`nContent-Type: $type; charset=utf-8`r`nContent-Length: $($b.Length)`r`nCache-Control: no-store`r`n" +
           "X-Content-Type-Options: nosniff`r`nReferrer-Policy: no-referrer`r`nX-Frame-Options: DENY`r`nConnection: close`r`n`r`n"
    $hb = [Text.Encoding]::ASCII.GetBytes($hdr)
    $stream.Write($hb, 0, $hb.Length); $stream.Write($b, 0, $b.Length); $stream.Flush()
}
$ReqLog = Join-Path $UiLog 'requests.log'
function Write-ReqLog([string]$t) {
    try {
        if ((Test-Path $ReqLog) -and (Get-Item $ReqLog).Length -gt 512KB) { Move-Item $ReqLog "$ReqLog.old" -Force }
        Add-Content -Path $ReqLog -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') [$PID] $t" -Encoding UTF8
    } catch { }
}
function To-Json($o) { ConvertTo-Json -InputObject $o -Depth 8 -Compress }   # -InputObject: a one-item list stays a list
function Write-JLog([hashtable]$e) { $e.time = (Get-Date).ToString('o'); ($e | ConvertTo-Json -Compress -Depth 6) | Add-Content -Encoding UTF8 $JLog }

function Invoke-Api($req) {
    $set = Get-Settings
    $route = ($req.Path -split '\?')[0]
    $in = if ($req.Body) { $req.Body | ConvertFrom-Json } else { $null }
    switch -Regex ($route) {
        '^/api/status$' {
            Start-KitOllama
            $m = try { Select-Model -Role planner -Url $OllamaUrl } catch { '' }
            $pol = Get-KitPolicy
            $sac = Get-SmartAppControl
            return [ordered]@{ system = $Plat.Key; ramGB = (Get-RamGB); vramGB = (Get-VramGB); model = $m; ollama = (Test-Ollama)
                               managed = $pol.managed; policyMessage = $pol.message; unattended = $pol.unattended
                               smartAppControl = $(if ($sac.Enforcing) { $sac.Message } else { '' })
                               engine = [bool](Get-KitPython); startedOllama = [bool]$ollamaProc; installing = (Get-KitInstalling)
                               agent = [ordered]@{ screen = [bool]$Plat.IsWindows; admin = [bool]($Plat.IsWindows -and $pol.admin); model = (Get-AgentModel); approve = (Get-AgentSettings).approve } }
        }
        '^/api/tasks$' { return , @(Get-Journeys | ForEach-Object { Get-TaskView $_ $set }) }
        '^/api/plan$' {
            $text = [string]$in.text
            if (-not $text.Trim()) { return [ordered]@{ ok = $false; message = 'Type what you want done.' } }
            $js = @(Get-Journeys | Where-Object { $_.audience -ne 'technician' })      # engine self-tests etc. stay in ask.bat
            $model = Select-Model -Role planner -Url $OllamaUrl
            $plan = (Invoke-Planner -Text $text -Journeys $js -Model $model -OllamaUrl $OllamaUrl).Plan
            $j = $js | Where-Object { $_.id -eq $plan.journey_id } | Select-Object -First 1
            $sure = $j -and [double]$plan.confidence -ge 0.6
            $vals = [ordered]@{}; $bad = @()
            if ($j) {
                foreach ($p in @($j.params) | Where-Object { $_ }) {
                    $v = if ($plan.params -and $plan.params.PSObject.Properties[$p.name]) { [string]$plan.params.($p.name) } else { '' }
                    if (-not $v -and $p.default) { $v = [string]$p.default }
                    $vals[$p.name] = $v
                    if (($p.required -and -not $v) -or ($v -and $p.pattern -and $v -notmatch $p.pattern)) { $bad += $p.name }
                }
            }
            # Unsure plans are logged here; a sure plan is logged once, by ask.ps1, when it runs (or by /api/feedback if declined).
            if (-not $sure) { Write-JLog @{ prompt = $text; planner = "local model ($model)"; model = $model; confidence = $plan.confidence; outcome = 'unsure'; plan = $plan } }
            return [ordered]@{ ok = $true; sure = [bool]$sure; confidence = $plan.confidence; reason = $plan.reason; question = $plan.question
                               check = $plan.grounding; task = $(if ($j) { Get-TaskView $j $set } else { $null }); values = $vals; invalid = $bad; model = $model }
        }
        '^/api/run$' {
            $j = Get-Journeys | Where-Object { $_.id -eq [string]$in.journey } | Select-Object -First 1
            if (-not $j) { return [ordered]@{ ok = $false; message = 'Unknown task.' } }
            foreach ($p in @($j.params) | Where-Object { $_ }) {
                $v = [string]$in.values.($p.name)
                if ($p.required -and -not $v) { return [ordered]@{ ok = $false; message = "Please fill in: $($p.description)" } }
                if ($v -and $p.pattern -and $v -notmatch $p.pattern) { return [ordered]@{ ok = $false; message = "That doesn't look right for: $($p.description)" } }
            }
            if ($j.risk -eq 'irreversible' -and [string]$in.confirm -ne 'YES') { return [ordered]@{ ok = $false; needYes = $true; message = "This can't be undone. Type YES to confirm." } }
            $meta = [ordered]@{ via = $(if ($in.inboxId) { 'page, from a message' } else { 'page' }); prompt = [string]$in.prompt; proposed = $(if ($in.proposed) { $in.proposed } else { $in.values }); values = $in.values }
            $rid = Start-Run $j.id $meta
            if ($in.inboxId) { Set-InboxStatus ([string]$in.inboxId) 'approved' }
            return [ordered]@{ ok = $true; run = $rid }
        }
        '^/api/run/([\w-]+)$' { $v = Get-RunView $Matches[1]; if ($v) { return $v } else { return [ordered]@{ ok = $false; message = 'No such run.' } } }
        '^/api/record/start$' {
            try { $id = Start-Recording } catch { return [ordered]@{ ok = $false; message = $_.Exception.Message } }
            return [ordered]@{ ok = $true; id = $id }
        }
        '^/api/record/status$' { $qs = @{}; ($req.Path -split '\?', 2)[1] -split '&' | Where-Object { $_ -match '=' } | ForEach-Object { $k, $v = $_ -split '=', 2; $qs[$k] = [Uri]::UnescapeDataString($v) }; return (Get-RecordingView ([string]$qs.id)) }
        '^/api/record/stop$' { return (Stop-Recording ([string]$in.id)) }
        '^/api/record/save$' { return (Save-RecordedTask $in) }
        '^/api/schedules$' { return , @(Get-KitSchedules | ForEach-Object { [ordered]@{ name = $_.Name; journey = $_.Journey; next = "$($_.Next)"; broken = [bool]$_.Broken } }) }
        '^/api/schedule$' {
            $sargs = @{ Journey = [string]$in.journey; Values = ($in.values | ConvertTo-Json -Depth 5 -Compress); At = [string]$in.at }
            if ($in.days) { $sargs.Days = @($in.days) }
            if ($in.name) { $sargs.Name = [string]$in.name }
            $o = & (Join-Path $Here 'schedule.ps1') @sargs *>&1 | Out-String
            return [ordered]@{ ok = $true; message = $o.Trim() }
        }
        '^/api/unschedule$' { & (Join-Path $Here 'schedule.ps1') -Remove ([string]$in.name) *>&1 | Out-Null; return [ordered]@{ ok = $true } }
        '^/api/feedback$' {   # "Not this task" / "Not now" on the page: same log entry ask.ps1 writes when you decline
            Write-JLog @{ prompt = [string]$in.prompt; planner = 'local model (via page)'; journey = [string]$in.journey; proposed = $in.proposed
                          outcome = 'declined'; reason = $(if ($in.reason -eq 'wrong task') { 'wrong task' } else { 'not now' }) }
            return [ordered]@{ ok = $true }
        }
        '^/api/inbox$' { return , @(Get-InboxItems) }
        '^/api/inbox/dismiss$' { Set-InboxStatus ([string]$in.id) 'dismissed'; return [ordered]@{ ok = $true } }
        '^/api/watch$' { return (Get-WatchView) }
        '^/api/watch/start$' {
            if ((Get-WatchView).running) { return [ordered]@{ ok = $true; message = 'Already watching.' } }
            $a = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Here 'watch.ps1')`"" + $(if ($in.dryRun) { ' -DryRun' } else { '' })
            $sp = @{ FilePath = (Get-KitShell); ArgumentList = $a; PassThru = $true; WorkingDirectory = $Here
                     RedirectStandardOutput = (Join-Path $Log 'watch.out'); RedirectStandardError = (Join-Path $Log 'watch.err') }
            if ($Plat.IsWindows) { $sp.WindowStyle = 'Hidden' }
            $null = Start-Process @sp
            Start-Sleep -Seconds 2
            return [ordered]@{ ok = $true; message = 'Watching started.' }
        }
        '^/api/watch/stop$' { [IO.File]::WriteAllText((Join-Path $Log 'watch.stop'), 'stop'); return [ordered]@{ ok = $true; message = 'Stopping (it finishes the message it is on first).' } }
        '^/api/watch/connect$' {
            $setup = Join-Path $script:KitRoot 'tools/ms365/setup-ms365.ps1'
            $flags = $(if ($in.teams) { ' -Teams' } else { '' }) + $(if (Get-Ms365Entry) { ' -Login' } else { '' })
            return [ordered]@{ ok = $true; message = (Start-Terminal "& $(& $q $setup)$flags" 'ms365') }
        }
        '^/api/watch/test-notice$' {
            # A fresh install has no notify.urls: notices then only reach the hidden console window, so say so.
            if (-not @(Get-NotifyTargets | Where-Object { $_ -ne 'console' }).Count) {
                return [ordered]@{ ok = $false; message = 'No notice service is set up on this computer yet, so there is nowhere to send it. Setup (top right) > Notices: add Telegram or email, then test again.' }
            }
            $r = @(Send-Notice -Title 'Open Cruise Control' -Body 'Test notice: if you can read this, notices reach you.')
            $bad = @($r | Where-Object { -not $_.Ok })
            return [ordered]@{ ok = -not $bad; message = $(if ($bad) { ($bad | ForEach-Object { "$($_.Target): $($_.Error)" }) -join '; ' } else { "Sent to: $(($r | ForEach-Object { $_.Target }) -join ', ')" }) }
        }
        '^/api/setup/run$' {   # the wizard's "set it up" buttons: a fixed list, each opens a window you can watch
            $act = $SetupActions[[string]$in.id]
            if (-not $act) { return [ordered]@{ ok = $false; message = 'Unknown setup step.' } }
            if (Get-KitInstalling) { return [ordered]@{ ok = $false; message = 'The installer is still running and sets this up itself. Wait for it to finish (this page shows when).' } }
            if ($act.Windows -and -not $Plat.IsWindows) { return [ordered]@{ ok = $false; message = 'That one is for Windows.' } }
            $r = Start-Terminal $act.Cmd "setup-$($in.id)"
            if ($r -eq 'opened') { $script:SetupStarted[[string]$in.id] = Get-Date }   # Settings shows it as under way
            return [ordered]@{ ok = ($r -eq 'opened'); message = $(if ($r -eq 'opened') { "A window opened for: $($act.Title). Come back and press Check again when it says it's done." } else { $r }) }
        }
        '^/api/shortcut$' { return (New-KitShortcut) }
        '^/api/away$' { return (Get-AwayView) }
        '^/api/away/start$' {
            if ((Get-AwayView).on) { return [ordered]@{ ok = $true; message = 'Away mode is already on.' } }
            if (-not (Get-KitPolicy).unattended) { return [ordered]@{ ok = $false; message = 'Your organization has switched off unattended runs, so away mode is off here.' } }
            $sp = @{ FilePath = (Get-KitShell); ArgumentList = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Here 'away.ps1')`""; PassThru = $true; WorkingDirectory = $Here
                     RedirectStandardOutput = (Join-Path $Log 'away.out'); RedirectStandardError = (Join-Path $Log 'away.err') }
            if ($Plat.IsWindows) { $sp.WindowStyle = 'Hidden' }
            $null = Start-Process @sp
            for ($i = 0; $i -lt 20 -and -not (Test-AwayOn); $i++) { Start-Sleep -Milliseconds 500 }
            return [ordered]@{ ok = (Test-AwayOn); message = $(if (Test-AwayOn) { 'Away mode is on. Go - your phone has it.' } else { "Away mode didn't start: see logs\away.err." }) }
        }
        '^/api/away/stop$' {
            New-Item -ItemType Directory -Force $AwayDir | Out-Null
            [IO.File]::WriteAllText((Join-Path $AwayDir 'away.stop'), 'stop')
            return [ordered]@{ ok = $true; message = 'Stopping: your briefing appears here in a moment.' }
        }
        '^/api/away/settings$' {
            $ch = @{}
            if ($in.directives) { $dd = [ordered]@{}; foreach ($k in 'messages', 'respond', 'alerts', 'updates', 'jobs') { $dd[$k] = [bool]$in.directives.$k }; $ch.directives = $dd }
            if ($null -ne $in.mention) { $mn = ([string]$in.mention).Trim(); if ($mn -and $mn -notmatch '^@[A-Za-z0-9_]{4,32}$') { return [ordered]@{ ok = $false; message = 'A Telegram username looks like @name (5-32 letters, digits or _).' } }; $ch.mention = $mn }
            if ($null -ne $in.important_senders) { $ch.important_senders = @(([string]$in.important_senders -split '[,;\n]') | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
            foreach ($k in 'share_text', 'end_on_return') { if ($null -ne $in.$k) { $ch[$k] = [bool]$in.$k } }
            if ($null -ne $in.reply_footer) { $ch.reply_footer = ([string]$in.reply_footer).Trim() }
            if ($null -ne $in.decision_minutes) { $ch.decision_minutes = [math]::Max(5, [math]::Min(1440, [int]$in.decision_minutes)) }
            if ($in.send_as_me -eq $false) { $ch.send_as_me = $false; $ch.risk_accepted = '' }
            Save-AwaySettings $ch
            return [ordered]@{ ok = $true; message = 'Saved. Away mode uses these the next time it starts.' }
        }
        '^/api/away/accept-risk$' {
            if ([string]$in.typed -cne $RiskPhrase) { return [ordered]@{ ok = $false; message = "Type exactly: $RiskPhrase" } }
            Save-AwaySettings @{ send_as_me = $true; risk_accepted = (Get-Date).ToString('o') }
            Write-AwayJournal 'risk' 'Owner accepted the risk of sending replies as them' @{ when = (Get-Date).ToString('o'); computer = $env:COMPUTERNAME; user = [Environment]::UserName }
            return [ordered]@{ ok = $true; message = 'On. When you pick a reply on your phone, it is sent as you. To use Microsoft 365: tools\ms365\setup-ms365.ps1 -Login -Replies (once).' }
        }
        '^/api/away/pair$' {
            if (-not (Get-TgConfig)) { return [ordered]@{ ok = $false; message = 'Set up Telegram first (Setup > Notices).' } }
            $b = New-Object byte[] 4; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
            $code = '{0:D6}' -f ([BitConverter]::ToUInt32($b, 0) % 1000000)
            New-Item -ItemType Directory -Force $AwayDir | Out-Null
            [IO.File]::WriteAllText((Join-Path $AwayDir 'pair.json'), ([ordered]@{ code = $code; expires = (Get-Date).AddMinutes(10).ToString('o') } | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
            $tgf = Join-Path $AwayDir 'tg.json'
            if (Test-Path $tgf) { $t = Get-Content $tgf -Raw | ConvertFrom-Json; $t.user_id = $null; $t.username = ''; [IO.File]::WriteAllText($tgf, ($t | ConvertTo-Json), (New-Object Text.UTF8Encoding($false))) }
            return [ordered]@{ ok = $true; code = $code; message = "Send this to your bot within 10 minutes: /pair $code  (away mode must be on to hear it)" }
        }
        '^/api/telegram/start$' {
            # Connect Telegram without typing addresses: check the bot token, then the page shows a QR code that opens
            # the bot with a one-time code. Tapping Start in Telegram sends "/start <code>"; /api/telegram/check finds it.
            $allow = (Get-KitPolicy).notify_allow
            if ($null -ne $allow -and $allow -notcontains 'tgram') { return [ordered]@{ ok = $false; message = "Your organization only allows notices by: $($allow -join ', ')" } }
            $token = ([string]$in.token).Trim()
            # People paste BotFather's whole message (often squashed onto one line): pick the token out of it.
            if ($token -match '(?<![\w:])(\d{6,15}:[A-Za-z0-9_-]{30,60})(?![\w-])' -or $token -match '(?<!\d)(\d{6,15}:[A-Za-z0-9_-]{35})') { $token = $Matches[1] }
            if (-not $token) { $cfg = Get-TgConfig; if ($cfg) { $token = $cfg.Token } }
            if ($token -notmatch '^\d{5,15}:[A-Za-z0-9_-]{30,60}$') { return [ordered]@{ ok = $false; message = 'That isn''t a bot token. BotFather sends one like 123456789:AAH4k... (numbers, a colon, then about 35 letters). Paste all of it.' } }
            try { $me = Invoke-TgWith $token 'getMe' @{} 15 } catch { return [ordered]@{ ok = $false; message = $_.Exception.Message } }
            # 6 digits, easy to read off the screen and type. Guessing is capped: 5 wrong codes and it is cancelled.
            $rb = New-Object byte[] 4; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($rb)
            $code = '{0:D6}' -f ([BitConverter]::ToUInt32($rb, 0) % 1000000)
            New-Item -ItemType Directory -Force $AwayDir | Out-Null
            $exp = (Get-Date).AddMinutes(20).ToString('o')
            $cfg = Get-TgConfig
            if ($cfg -and $cfg.Token -eq $token) {          # pairing a different phone: away mode listens for the new one only
                $tgf = Join-Path $AwayDir 'tg.json'
                if (Test-Path $tgf) { $t = Get-Content $tgf -Raw -Encoding UTF8 | ConvertFrom-Json; $t.user_id = $null; $t.username = ''; [IO.File]::WriteAllText($tgf, ($t | ConvertTo-Json), (New-Object Text.UTF8Encoding($false))) }
            }
            $u8 = New-Object Text.UTF8Encoding($false)
            Remove-Item (Join-Path $AwayDir 'tg-candidate.json') -Force -ErrorAction SilentlyContinue
            [IO.File]::WriteAllText((Join-Path $AwayDir 'tg-connect.json'), ([ordered]@{ token = $token; bot = [string]$me.username; code = $code; expires = $exp; started = (Get-Date).ToString('o'); bad = @() } | ConvertTo-Json), $u8)
            [IO.File]::WriteAllText((Join-Path $AwayDir 'pair.json'), ([ordered]@{ code = $code; expires = $exp } | ConvertTo-Json), $u8)   # away mode, if it's on, pairs with it too
            $link = "https://t.me/$($me.username)?start=$code"
            return [ordered]@{ ok = $true; bot = "@$($me.username)"; link = $link; code = $code
                               message = "Scan the code with your phone (or open the link), then tap Start in Telegram." }
        }
        '^/api/telegram/check$' {
            # Two ways to finish: the one-time code arrives (from the link's Start, or typed), or the page shows who
            # messaged the bot and the owner presses Connect on this PC (like a sign-in prompt: nothing to type).
            $st = Get-TgConnectState
            if ($st.done) { return $st.done }
            $p = $st.p; $ups = $st.ups
            $hit = $ups | Where-Object { $_.message -and $_.message.chat.type -eq 'private' -and ([string]$_.message.text) -match "(^|[\s/])$([regex]::Escape($p.code))(\s|$)" } | Select-Object -Last 1
            if ($hit) { return (Complete-TgConnect $p $hit.message $ups) }
            # Wrong 6-digit codes count once each (by update id); 5 of them cancel this code.
            $bad = @($p.bad | Where-Object { $_ })
            foreach ($u in $ups) { if ($u.message -and $u.message.chat.type -eq 'private' -and ([string]$u.message.text).Trim() -match '^(?:/(?:start|pair)\s+)?\d{6}$' -and $bad -notcontains [long]$u.update_id) { $bad += [long]$u.update_id } }
            if ($bad.Count -ne @($p.bad | Where-Object { $_ }).Count) {
                $p.bad = $bad; [IO.File]::WriteAllText($st.file, ($p | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
            }
            if ($bad.Count -ge 5) {
                Remove-Item $st.file, (Join-Path $AwayDir 'pair.json'), (Join-Path $AwayDir 'tg-candidate.json') -Force -ErrorAction SilentlyContinue
                return [ordered]@{ ok = $false; done = $false; message = 'Five wrong codes were sent to the bot, so that code is cancelled. Press the button again for a new one.' }
            }
            $who = @(Get-TgCandidates $st | ForEach-Object { [ordered]@{ id = $_.id; name = $_.name; username = $_.username } })
            if ($who.Count) {
                return [ordered]@{ ok = $true; done = $false; seen = $who.Count; who = $who; code = $p.code; bot = "@$($p.bot)"
                                   message = 'Someone messaged your bot. If it''s you, press Connect.' }
            }
            return [ordered]@{ ok = $true; done = $false; seen = 0; code = $p.code; bot = "@$($p.bot)"; message = 'Waiting for you to tap Start in Telegram...' }
        }
        '^/api/telegram/confirm$' {
            # The owner pressed Connect next to a name: only someone who messaged the bot during this attempt can be picked.
            $st = Get-TgConnectState
            if ($st.done) { return $st.done }
            $pick = [string]$in.id
            $c = @(Get-TgCandidates $st) | Where-Object { [string]$_.id -eq $pick } | Select-Object -First 1
            if (-not $c) { return [ordered]@{ ok = $false; done = $false; message = 'That message is gone. Send the bot any message and try again.' } }
            return (Complete-TgConnect $st.p $c.msg $st.ups)
        }
        '^/api/away/answer$' {
            if (-not [string]$in.id) { return [ordered]@{ ok = $false; message = 'Which choice?' } }
            New-Item -ItemType Directory -Force $AwayDir | Out-Null
            $line = [ordered]@{ id = [string]$in.id; letter = [string]$in.letter; text = [string]$in.text; time = (Get-Date).ToString('o') } | ConvertTo-Json -Compress
            Add-Content -Path (Join-Path $AwayDir 'answers.jsonl') -Value $line -Encoding UTF8
            return [ordered]@{ ok = $true; message = 'Sent to away mode.' }
        }
        '^/api/setup/part$' {
            # Settings > This computer, one row at a time (asked 2026-12-21: "Checking this computer..." sat there while
            # everything was worked out in one go). 'list' answers at once; each row is then checked on its own, and a
            # row whose setup window is open shows as under way.
            $part = [string]$in.part
            $since = $null
            if ($script:SetupStarted.ContainsKey($part)) { $since = [int][math]::Floor(((Get-Date) - $script:SetupStarted[$part]).TotalMinutes) }
            if ($since -ne $null -and $since -gt 120) { $since = $null }
            switch ($part) {
                'list' {
                    return [ordered]@{ ok = $true; installing = (Get-KitInstalling); done = (Test-Path (Join-Path $Log 'onboarding-done'))
                                       windows = [bool]$Plat.IsWindows; ramGB = (Get-RamGB); vramGB = (Get-VramGB) }
                }
                'model' {
                    Start-KitOllama
                    $up = Test-Ollama
                    return [ordered]@{ ok = $up; agent = $(if ($up) { Get-AgentModel } else { '' }); since = $since }
                }
                'engine' {
                    $py = [bool](Get-KitPython)
                    return [ordered]@{ ok = $py; since = $since
                                       detail = $(if ($py) { 'The agent, notices and the add-ons run on it.' } else { 'Run the installer again, or setup-openadapt.ps1 (Windows) / setup-platform.ps1 -OpenAdapt (Mac/Linux).' }) }
                }
                'agent' {
                    $row = @(Get-AddonStatus | Where-Object { $_.id -eq 'agent' }) | Select-Object -First 1
                    if (-not $row) { return [ordered]@{ ok = $true; none = $true } }
                    $row.since = $since; return $row
                }
                'shortcut' { return (Test-KitShortcut) }
            }
            return [ordered]@{ ok = $false; message = "Unknown part: $part" }
        }
        '^/api/setup$' {   # the setup wizard's facts, worked out fresh each time
            $entries = @(Get-LogEntries $JLog)
            $js = Get-Journeys
            $own = @($js | Where-Object { Get-MacroCommand $_ })
            $nt = @(Get-NotifyTargets | Where-Object { $_ -ne 'console' })
            $wcfg = Join-Path $Here 'watch.json'
            $msgOn = if (Test-Path $wcfg) { [bool](@((Get-Content $wcfg -Raw | ConvertFrom-Json).sources | Where-Object { $_.enabled -ne $false -and $_.type -ne 'folder' })) } else { $false }
            Start-KitOllama
            $up = Test-Ollama
            return [ordered]@{
                done = (Test-Path (Join-Path $Log 'onboarding-done'))
                installing = (Get-KitInstalling)
                steps = @(
                    [ordered]@{ id = 'model'; ok = $up; title = 'Model engine running'; detail = $(if ($up) { "Using $(Select-Model -Role planner -Url $OllamaUrl), the best model that fits this computer." } else { 'Start Ollama, or copy the kit''s Ollama to this computer with setup-platform.ps1.' }) }
                    [ordered]@{ id = 'engine'; ok = [bool](Get-KitPython); title = 'Python engine installed'; detail = $(if (Get-KitPython) { 'The agent, notices and the add-ons run on it.' } else { 'Run the installer again, or setup-openadapt.ps1 (Windows) / setup-platform.ps1 -OpenAdapt (Mac/Linux).' }) }
                    [ordered]@{ id = 'record'; ok = [bool]$own; title = 'Record your first task'; detail = $(if ($own) { "Recorded: $(($own | ForEach-Object { $_.title }) -join ', ')" } elseif ($Plat.IsWindows) { 'Press Record, do something you do every week (an email, a ticket, an update), press Stop, then say what it is for.' } else { 'Recording works on Windows.' }) }
                    [ordered]@{ id = 'notify'; ok = [bool]$nt; title = 'Get notices on your phone (optional)'; detail = $(if ($nt) { "Notices go to: $(($nt | ForEach-Object { $_ -replace '://.*$', '' }) -join ', ')" } else { 'Telegram or email, for things that need you while you''re away.' }) }
                    [ordered]@{ id = 'messages'; ok = $msgOn; title = 'Watch your messages (optional)'; detail = $(if ($msgOn) { 'A mail or Teams source is switched on.' } else { 'Let trusted senders trigger trained tasks by email or Teams.' }) }
                )
                system = [ordered]@{ name = $Plat.Key; ramGB = (Get-RamGB); vramGB = (Get-VramGB); ollama = $up
                                     model = $(if ($up) { Select-Model -Role planner -Url $OllamaUrl } else { $null }); windows = [bool]$Plat.IsWindows }
                addons = @(Get-AddonStatus)
                shortcut = (Test-KitShortcut)
                policy = [ordered]@{ managed = [bool](Get-KitPolicy).managed; message = [string](Get-KitPolicy).message }
            }
        }
        '^/api/update/status$' { if ($in -and $in.force) { Remove-Item $UpdateCache -Force -ErrorAction SilentlyContinue }; return (Get-UpdateView) }
        '^/api/update/apply$' {
            $v = Get-UpdateView
            if ($v.disabled) { return [ordered]@{ ok = $false; message = $v.message } }
            if (Get-KitInstalling) { return [ordered]@{ ok = $false; message = 'The installer is still running. Update once it has finished.' } }
            if (($runs.Values | Where-Object { -not $_.Proc.HasExited }) -or ($AgentRuns.Values | Where-Object { $_ -and -not $_.HasExited })) {
                return [ordered]@{ ok = $false; message = 'A task is still running. Let it finish (or stop it), then update.' }
            }
            # A window you can watch: it waits for this page to close (so no file is in use), updates, and opens it again.
            if ($Plat.IsWindows) {
                Start-Process (Get-KitShell) -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Here 'update.ps1')`" -Apply -WaitPid $PID -Restart" -WorkingDirectory $Here
            } else {
                $r = Start-Terminal "& '$((Join-Path $Here 'update.ps1') -replace "'", "''")' -Apply -WaitPid $PID -Restart" 'update'
                if ($r -ne 'opened') { return [ordered]@{ ok = $false; message = $r } }
            }
            $script:quit = $true
            return [ordered]@{ ok = $true; message = 'Updating. This page closes now and opens again when the update is done (about a minute).' }
        }
        '^/api/update/settings$' {
            $f = Join-Path $Here 'settings.json'
            $all = if (Test-Path $f) { Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{} }
            $u = if ($all.updates) { $all.updates } else { [pscustomobject]@{} }
            if ($null -ne $in.auto) { $u | Add-Member -NotePropertyName auto -NotePropertyValue ([bool]$in.auto) -Force }
            if ($null -ne $in.channel -and [string]$in.channel -in 'main', 'release') { $u | Add-Member -NotePropertyName channel -NotePropertyValue ([string]$in.channel) -Force }
            if ($null -ne $in.check) { $u | Add-Member -NotePropertyName check -NotePropertyValue ([bool]$in.check) -Force }
            $all | Add-Member -NotePropertyName updates -NotePropertyValue $u -Force
            [IO.File]::WriteAllText($f, ($all | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
            $sch = ''                                      # the idle update's scheduled task follows "auto" (update.ps1 -Schedule)
            if ($null -ne $in.auto -and $Plat.IsWindows) {
                $sch = try { [string](& (Get-KitShell) -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Here 'update.ps1') $(if ($in.auto) { '-Schedule' } else { '-Unschedule' }) 2>&1 | Select-Object -Last 1) } catch { '' }
            }
            return [ordered]@{ ok = $true; message = "Saved.$(if ($sch) { " $sch" })" }
        }
        '^/api/onboarding/done$' { [IO.File]::WriteAllText((Join-Path $Log 'onboarding-done'), (Get-Date).ToString('o')); return [ordered]@{ ok = $true } }
        '^/api/notify/set$' {
            $u = ([string]$in.url).Trim()
            if ($u -notmatch '^(tgram|mailto|mailtos|discord|ntfy|ntfys|msteams|slack|pover|gotify|gotifys)://\S+$') { return [ordered]@{ ok = $false; message = 'That doesn''t look like a notice address. Telegram ones look like tgram://<bot token>/<chat id>.' } }
            $allow = (Get-KitPolicy).notify_allow
            if ($null -ne $allow -and $allow -notcontains ($u -split '://')[0]) { return [ordered]@{ ok = $false; message = "Your organization only allows notices by: $($allow -join ', ')" } }
            $f = Join-Path $Here 'notify.urls'
            [IO.File]::WriteAllText($f, "# Where notices go (set from the page). Keep this file private: it holds tokens.`n$u`n", (New-Object Text.UTF8Encoding($false)))
            $r = @(Send-Notice -Title 'Open Cruise Control' -Body 'Notices are set up. You will hear from me here when something needs you.')
            $bad = @($r | Where-Object { -not $_.Ok })
            return [ordered]@{ ok = -not $bad; message = $(if ($bad) { "Saved, but the test notice failed: $(($bad | ForEach-Object { $_.Error }) -join '; ')" } else { 'Saved, and a test notice is on its way.' }) }
        }
        '^/api/agent/start$' {
            $text = ([string]$in.text).Trim()
            if (-not $text) { return [ordered]@{ ok = $false; message = 'Type what you want done.' } }
            if (-not $in.macro) {                                        # a recorded task replays without the agent or a model
                if (-not (Test-PolicyTask 'figure-it-out')) { return [ordered]@{ ok = $false; message = 'Your organization has switched off the agent (policy.json).' } }
                if (-not (Test-Ollama)) { return [ordered]@{ ok = $false; message = 'The model engine isn''t running. Setup > Model engine > Start.' } }
            }
            try { $id = Start-Agent $text ([string]$in.learned) ([string]$in.after) ([string]$in.macro) $in.values } catch { return [ordered]@{ ok = $false; message = $_.Exception.Message } }
            return [ordered]@{ ok = $true; run = $id }
        }
        '^/api/agent/admin$' {
            # Admin mode: admin-task.ps1 opens its own window, Windows asks for admin, and the person confirms and answers
            # there (this page can't answer an administrator's questions, on purpose: nothing else on the PC could either).
            $text = ([string]$in.text).Trim()
            if (-not $text) { return [ordered]@{ ok = $false; message = 'Type what you want done.' } }
            if (-not $Plat.IsWindows) { return [ordered]@{ ok = $false; message = 'Admin mode is for Windows.' } }
            if (-not (Get-KitPolicy).admin) { return [ordered]@{ ok = $false; message = 'Your organization has switched off admin mode (policy.json).' } }
            if (-not (Test-Ollama)) { return [ordered]@{ ok = $false; message = 'The model engine isn''t running. Setup > Model engine > Start.' } }
            $tf = Join-Path $Log ('admin-request-' + [guid]::NewGuid().ToString('n').Substring(0, 8) + '.txt')
            [IO.File]::WriteAllText($tf, $text, (New-Object Text.UTF8Encoding($false)))
            Start-Process -FilePath (Get-Process -Id $PID).Path -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Here 'admin-task.ps1')`" -TaskFile `"$tf`""
            return [ordered]@{ ok = $true; message = 'A new window opened: choose Yes on Windows'' admin prompt, then confirm the task and answer its questions in the administrator window.' }
        }
        '^/api/agent/events$' {
            $q = @{}; ($req.Path -split '\?', 2)[1] -split '&' | Where-Object { $_ -match '=' } | ForEach-Object { $k, $v = $_ -split '=', 2; $q[$k] = [Uri]::UnescapeDataString($v) }
            return (Get-AgentEvents ([string]$q.run) ([int]$q.since))
        }
        '^/api/agent/reply$' {
            $dir = Get-AgentRunDir ([string]$in.run)
            if (-not $dir -or [string]$in.id -notmatch '^([a-f0-9]{10}|say)$') { return [ordered]@{ ok = $false; message = 'No such question.' } }
            $line = (To-Json ([ordered]@{ id = [string]$in.id; text = [string]$in.text; t = (Get-Date).ToString('s') })) + "`n"
            [IO.File]::AppendAllText((Join-Path $dir 'inbox.jsonl'), $line, (New-Object Text.UTF8Encoding($false)))
            return [ordered]@{ ok = $true }
        }
        '^/api/agent/stop$' {
            $dir = Get-AgentRunDir ([string]$in.run)
            if (-not $dir) { return [ordered]@{ ok = $false; message = 'No such run.' } }
            [IO.File]::WriteAllText((Join-Path $dir 'stop'), (Get-Date).ToString('o'))
            $p = $AgentRuns[[string]$in.run]
            if ($in.force -and $p -and -not $p.HasExited) {
                if ($Plat.IsWindows) { & taskkill.exe /T /F /PID $p.Id 2>&1 | Out-Null } else { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
                return [ordered]@{ ok = $true; message = 'Ended it.' }
            }
            return [ordered]@{ ok = $true; message = 'Stopping after the current step.' }
        }
        '^/api/agent/save$' {
            $dir = Get-AgentRunDir ([string]$in.run)
            $st = if ($dir -and (Test-Path (Join-Path $dir 'state.json'))) { try { Read-Shared (Join-Path $dir 'state.json') | ConvertFrom-Json } catch { $null } }
            if (-not $st -or $st.outcome -ne 'done' -or -not @($st.steps).Count) { return [ordered]@{ ok = $false; message = 'Only a run that finished, and did something, can be saved as a task.' } }
            if ($st.learned) { return [ordered]@{ ok = $false; message = 'That run followed a saved task already.' } }
            if ($st.saved_as) { return [ordered]@{ ok = $false; message = "It's already saved as $($st.saved_as)." } }
            $AgentRuns["$([string]$in.run).save"] = Start-AgentProc $dir @('--save-run', $dir)
            return [ordered]@{ ok = $true; message = 'Saving: it writes a short description of what worked.' }
        }
        '^/api/agent/runs$' { return , @(Get-AgentRunList) }
        '^/api/agent/settings$' {
            # Only the keys given change; everything else in settings.json (and in its agent block) stays as it is.
            $f = Join-Path $Here 'settings.json'
            $all = if (Test-Path $f) { Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{} }
            $cur = Get-AgentSettings
            $new = [ordered]@{}
            if ($all.agent) { $all.agent.PSObject.Properties | ForEach-Object { $new[$_.Name] = $_.Value } }   # voice, voice_engine, ...
            $new.model = $cur.model; $new.approve = $cur.approve; $new.max_steps = $cur.max_steps; $new.context = $cur.context
            if ($null -ne $in.model) { $m = ([string]$in.model).Trim(); if ($m -and $m -notmatch '^[\w.:/-]{1,80}$') { return [ordered]@{ ok = $false; message = 'That isn''t a model name.' } }; $new.model = $m }
            if ($in.approve) { if ($in.approve -notin 'cant_undo', 'changes', 'never') { return [ordered]@{ ok = $false; message = 'Unknown approval mode.' } }; $new.approve = [string]$in.approve }
            if ($in.max_steps) { $new.max_steps = [math]::Max(5, [math]::Min(200, [int]$in.max_steps)) }
            if ($null -ne $in.voice) { $new.voice = [bool]$in.voice }
            if ($in.voice_engine) { if ($in.voice_engine -notin 'windows', 'whisper') { return [ordered]@{ ok = $false; message = 'Unknown voice engine.' } }; $new.voice_engine = [string]$in.voice_engine }
            $all | Add-Member -NotePropertyName agent -NotePropertyValue ([pscustomobject]$new) -Force
            [IO.File]::WriteAllText($f, ($all | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
            return [ordered]@{ ok = $true; message = 'Saved. The next request uses it.' }
        }
        '^/api/citrix$' {
            # Settings > Citrix and remote desktops: the mode, the shared folder, and the drives it could be.
            $f = Join-Path $Here 'settings.json'
            $c = try { (Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json).citrix } catch { $null }
            $mode = if ($c -and $c.mode -in 'auto', 'on', 'off') { [string]$c.mode } else { 'auto' }
            $shared = if ($c) { [string]$c.shared } else { '' }
            return [ordered]@{ ok = $true; mode = $mode; shared = $shared; inside = $(if ($c -and $c.inside) { [string]$c.inside } else { Get-InsidePath $shared })
                               drives = @(Get-SharedDrives) }
        }
        '^/api/citrix/save$' {
            $mode = [string]$in.mode
            if ($mode -notin 'auto', 'on', 'off') { return [ordered]@{ ok = $false; message = 'Unknown mode.' } }
            $shared = ([string]$in.shared).Trim()
            $inside = ([string]$in.inside).Trim()
            if ($shared) {
                if ($shared -notmatch '^([A-Za-z]:\\|\\\\[^\\]+\\[^\\]+)') { return [ordered]@{ ok = $false; message = 'Give a folder like D:\OCC-transfer or \\server\share\OCC.' } }
                if ($shared -match '^[A-Za-z]:\\?$' -or $shared -match '^\\\\[^\\]+\\[^\\]+\\?$') { $shared = Join-Path $shared 'OCC-transfer' }   # a whole drive: a folder of its own on it
                try { New-Item -ItemType Directory -Force $shared | Out-Null; $t = Join-Path $shared ".occ-write-test-$PID"; [IO.File]::WriteAllText($t, 'x'); Remove-Item $t -Force }
                catch { return [ordered]@{ ok = $false; message = "Can't write to $shared ($($_.Exception.Message))." } }
                if (-not $inside) {
                    $unc = ''
                    if ($shared -match '^([A-Za-z]):') { $d = @(Get-SharedDrives | Where-Object { $_.path -eq "$($Matches[1].ToUpper()):\" -and $_.kind -eq 'network' }) | Select-Object -First 1; if ($d) { $unc = ($d.inside -replace '\\$', '') } }
                    $inside = if ($unc) { ($unc + '\' + ($shared -replace '^[A-Za-z]:\\?', '')).TrimEnd('\') } else { Get-InsidePath $shared }
                }
            } else { $inside = '' }
            $f = Join-Path $Here 'settings.json'
            $all = if (Test-Path $f) { Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{} }
            $all | Add-Member -NotePropertyName citrix -NotePropertyValue ([pscustomobject][ordered]@{ mode = $mode; shared = $shared; inside = $inside }) -Force
            [IO.File]::WriteAllText($f, ($all | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
            return [ordered]@{ ok = $true; shared = $shared; inside = $inside
                               message = $(if ($shared) { "Saved. Files go through $shared here, which the session sees as $inside." } else { 'Saved.' }) }
        }
        '^/api/voice$' {   # what the Voice module shows: speaking, listening, Whisper, the current choices
            $v = try { & { . (Join-Path $Here 'voice.ps1'); Test-OccVoice } } catch { $null }
            $a = (Get-Settings).agent
            if (-not $v) { return [ordered]@{ ok = $false; message = 'Voice needs Windows (System.Speech).' } }
            return [ordered]@{ ok = $true; speak = $v.speak; voices = $v.voices; listen = $v.listen; microphone = $v.microphone
                               whisper = $v.whisper; whisper_model = $v.whisper_model; engine = $v.engine; on = [bool]$a.voice }
        }
        '^/api/agent/image$' {
            $dir = Get-AgentRunDir ([string]$in.run)
            if (-not $dir -or [string]$in.file -notmatch '^look\d{2,3}\.jpg$') { return [ordered]@{ ok = $false } }
            $f = Join-Path $dir ([string]$in.file)
            if (-not (Test-Path $f)) { return [ordered]@{ ok = $false } }
            return [ordered]@{ ok = $true; data = 'data:image/jpeg;base64,' + [Convert]::ToBase64String([IO.File]::ReadAllBytes($f)) }
        }
        '^/api/quit$' { $script:quit = $true; return [ordered]@{ ok = $true } }
        default { return $null }
    }
}

Write-Host "Open Cruise Control is open in your browser. Keep this window open while you use it; close it (or press Quit on the page) to stop." -ForegroundColor Cyan
Write-Host "  (only this computer can reach it: $("http://127.0.0.1:$Port"))" -ForegroundColor DarkGray
if (-not $NoBrowser) { Open-KitUrl $Url } else { Write-Host "  $Url" }

$script:quit = $false; $last = Get-Date
try {
    while (-not $script:quit) {
        if (-not $listener.Pending()) {
            Start-Sleep -Milliseconds 50
            if (((Get-Date) - $last).TotalMinutes -gt $IdleMinutes -and -not ($runs.Values | Where-Object { -not $_.Proc.HasExited }) -and
                -not ($AgentRuns.Values | Where-Object { $_ -and -not $_.HasExited })) { break }
            continue
        }
        $client = $listener.AcceptTcpClient(); $last = Get-Date
        try {
            # Browsers open spare connections and send nothing on them; one answers at a time, so each would hold every
            # other request for the whole wait (measured 2026-12-15: 4.3 s). A real request from this PC arrives in ms.
            $client.ReceiveTimeout = 2000; $client.SendTimeout = 10000      # a client that stops reading can't hold it either
            $s = $client.GetStream()
            $req = Read-Request $s
            if (-not $req) { continue }
            if ($okHosts -notcontains $req.Headers['host']) { Send-Response $s 403 'text/plain' 'Forbidden'; continue }
            $route = ($req.Path -split '\?')[0]
            if ($route -eq '/' -or $route -eq '/index.html') {
                if ($req.Path -notmatch "[?&]t=$Token(&|$)") { Send-Response $s 403 'text/plain' 'Open it from its Open-Cruise-Control icon.'; continue }
                Send-Response $s 200 'text/html' ($Page.Replace('__TOKEN__', $Token)); continue
            }
            if ($route -like '/api/*') {
                if ($req.Headers['x-kit-token'] -ne $Token) { Send-Response $s 403 'application/json' '{"ok":false,"message":"bad token"}'; continue }
                if ($req.Method -ne 'GET' -and $req.Headers['content-type'] -notlike 'application/json*') { Send-Response $s 400 'application/json' '{"ok":false}'; continue }
                # Each request in logs\ui\requests.log: one answers at a time, so if the page ever hangs again (2026-12-14:
                # Settings and Phone notices spun for good) the last "start" with no "done" names the request that hung.
                $t0 = Get-Date; Write-ReqLog "start $($req.Method) $route"
                try {
                    $r = Invoke-Api $req
                    if ($null -eq $r) { Send-Response $s 404 'application/json' '{"ok":false,"message":"not found"}' }
                    else { Send-Response $s 200 'application/json' (To-Json $r) }
                } catch { Write-ReqLog "error $route $($_.Exception.Message)"; Send-Response $s 500 'application/json' (To-Json ([ordered]@{ ok = $false; message = $_.Exception.Message })) }
                Write-ReqLog ("done  {0} {1:n0} ms" -f $route, ((Get-Date) - $t0).TotalMilliseconds)
                continue
            }
            Send-Response $s 404 'text/plain' 'Not found'
        } catch { } finally { $client.Close() }
    }
} finally {
    $listener.Stop()
    if ($ollamaProc -and -not $ollamaProc.HasExited) { Stop-Process -Id $ollamaProc.Id -Force -ErrorAction SilentlyContinue }
    Write-Host 'Open Cruise Control closed.'
}
