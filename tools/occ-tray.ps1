<#
  occ-tray.ps1 - Open Cruise Control's tray icon: starts at sign-in, shows how OCC is doing, opens it. No admin.
    occ-tray.bat              set it up: run now and at every sign-in (a shortcut in your Startup folder)
    occ-tray.bat run          just run now           occ-tray.bat uninstall    stop it and remove the shortcut
    occ-tray.bat check        the restart check once (what the icon does every 5 minutes), printed here
  The menu (a left or right click): what OCC is doing now (step N of M, how long, Stop, Show log), the page, model
  engine and agent, a pending Windows restart; Ask OCC (type a request, Enter: it runs in a terminal, console.ps1);
  Open OCC (the page in your browser), Open in a terminal, Talk to OCC; Quick tasks (Tune up this PC as administrator,
  Assess this PC, Wi-Fi survey, explain a screenshot, and your taught tasks with how far each is trusted); Portable
  apps (PortableApps.com apps on the kit's drive and the folders settings.json "portable_apps" lists, by category,
  the 5 you started last, and a search box); Tools (hardware inventory, devices on this network, install a command-line
  tool); Recent tasks (their answers); Settings (model engine, updates, Citrix mode, start at sign-in, logs); Exit.
  Live sign (asked 2026-12-21 and 2026-12-22): a dot on the icon says what OCC is doing, read every 2 seconds from the
  run's now.json: magenta, pulsing = working; amber = waiting for your answer or OK; red = a task stopped with a
  problem (until you open the menu); no dot = idle. A balloon only when that changes (waiting, done, a problem).
  At start, if the model engine is running, it loads the model a task would use, so the first task starts at once.
  Restarts (openadapt\status.ps1): when Windows is waiting to restart for updates, it tells you once (a balloon here,
  and your phone if notices are set up), since a restart stops what's running. After a restart, once you have signed
  in, it tells you OCC is back and marks runs the restart cut short as INTERRUPTED (the page offers "Run it again").
  Nothing of OCC can run before someone signs in to Windows, and a sign-in or password-change screen is always yours:
  if you got "restart pending" and no "back", the PC is waiting at the sign-in screen.
  Watchdog: if the model engine (Ollama) was running and stops, it starts it again (at most every 10 minutes) and says
  so; once a day it warns when the drive holding the models has under 10 GB free.
  Telegram: while away mode is off, it reads your bot every 10 seconds, so you can talk to OCC in plain words: the
  local model answers, a request runs at once (one that sends, replies, deletes, buys or submits waits for Run it),
  and a run's questions come with buttons
  (openadapt\tg-doorman.ps1, tg-chat.ps1, tg-relay.ps1; only the paired Telegram account; outbound HTTPS only).
  What it is NOT: no network listener, no keyboard or mouse hook, no admin; it reads process names, two registry keys
  and OCC's own logs. Log: logs\occ-tray.txt, state: logs\occ-tray-state.json.
#>
param([ValidateSet('', 'run', 'install', 'uninstall', 'check')][string]$Mode = '')
$ErrorActionPreference = 'Stop'
$Kit = Split-Path $PSScriptRoot -Parent
$Oa = Join-Path $Kit 'openadapt'
. (Join-Path $Oa 'status.ps1')
. (Join-Path $Oa 'agent-run.ps1')      # Start-KitModelEngine (the watchdog restarts a stopped engine)
. (Join-Path $Oa 'tg-doorman.ps1')
if (-not (Get-Command Get-TrustLevel -ErrorAction SilentlyContinue)) { . (Join-Path $Oa 'trust.ps1') }   # Quick tasks: taught tasks and their trust
if (-not (Get-Command Get-PortableApps -ErrorAction SilentlyContinue)) { . (Join-Path $Oa 'platform.ps1') }     # answers the Telegram bot while away mode is off
$Logs = Join-Path $Oa 'logs'; New-Item -ItemType Directory -Force $Logs | Out-Null
$LogFile = Join-Path $Logs 'occ-tray.txt'; $StateFile = Join-Path $Logs 'occ-tray-state.json'
$Lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'Open Cruise Control (tray).lnk'
$PsExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
function Log([string]$m) { Add-Content $LogFile "$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))  $m"; Write-Host $m }

function Install-Shortcut {
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($Lnk)
    $s.TargetPath = $PsExe
    $s.Arguments = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Mode run"
    $s.WorkingDirectory = $PSScriptRoot; $s.Description = 'Open Cruise Control: tray icon'
    $ico = Join-Path $Kit 'assets\occ.ico'; if (Test-Path $ico) { $s.IconLocation = "$ico,0" }
    $s.Save(); Log "Startup shortcut: $Lnk"
}
function Stop-Others {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match 'occ-tray\.ps1' -and $_.CommandLine -match '-Mode run' -and $_.ProcessId -ne $PID } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; Log "stopped the running tray icon ($($_.ProcessId))" }
}

# ---- restarts: "coming" once per pending restart, "back" once per boot -------------------------------------------
function Read-State { if (Test-Path $StateFile) { try { return (Get-Content $StateFile -Raw | ConvertFrom-Json) } catch { } }; [pscustomobject]@{ boot = ''; warned = '' } }
function Save-State($st) { $st | ConvertTo-Json | Set-Content $StateFile -Encoding UTF8 }
function Send-TrayNotice([string]$title, [string]$body) {
    try { if (-not (Get-Command Send-Notice -ErrorAction SilentlyContinue)) { . (Join-Path $Oa 'notify.ps1') }
          $null = Send-Notice -Title $title -Body $body; Log "notice sent: $title" }
    catch { Log "notice not sent ($($_.Exception.Message)): $title" }
}
# -> text for a balloon, or $null
function Invoke-RestartCheck {
    $st = Read-State; $boot = Get-LastBoot; $msg = $null
    $bootKey = if ($boot) { $boot.ToString('s') } else { '' }
    if ($bootKey -and $st.boot -and $st.boot -ne $bootKey) {                     # a restart since we last ran
        $cut = @(Set-InterruptedRuns $boot)
        $body = "Windows restarted at $($boot.ToString('h:mm tt, ddd MMM d')); you're signed in again and OCC is running."
        if ($cut) { $body += " Interrupted by the restart: $(($cut | ForEach-Object { '"' + $_.Task + '"' }) -join ', '). Open OCC to run them again." }
        Send-TrayNotice 'OCC is back after a restart' $body; $msg = $body; Log $body
        $st.warned = ''
    }
    if ($bootKey) { $st.boot = $bootKey }
    $why = Get-RestartPending
    if ($why -match 'Windows' -and $st.warned -ne $bootKey) {      # Update/servicing restart on their own; file renames alone wait for you
        $body = "Windows is waiting to restart ($why). When it does, anything OCC is running stops, and nothing of OCC runs until you sign in again. You'll get an 'OCC is back' message after."
        Send-TrayNotice 'Windows restart coming' $body; $msg = $body; Log $body
        $st.warned = $bootKey
    }
    Save-State $st
    $msg
}

if (-not $Mode) { $Mode = 'install' }      # the .bat with nothing after it: set it up
switch ($Mode) {
'uninstall' { Stop-Others; if (Test-Path $Lnk) { Remove-Item $Lnk -Force; Log 'removed the Startup shortcut' }; Log 'OCC tray icon removed.'; return }
'install' {
    Install-Shortcut; Stop-Others
    Start-Process $PsExe -ArgumentList "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Mode run" -WindowStyle Hidden
    Log 'OCC tray icon started (and starts at every sign-in).'; return
}
'check' { $m = Invoke-RestartCheck; if ($m) { $m } else { 'No restart since the last check, and none pending.' }; return }
}

# ---- run: one copy per user ------------------------------------------------------------------------------------
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\OCC-Tray', [ref]$created)
if (-not $created) { Write-Host 'The OCC tray icon is already running.'; return }
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$icon = New-Object System.Windows.Forms.NotifyIcon
$ico = Join-Path $Kit 'assets\occ.ico'
$icon.Icon = if (Test-Path $ico) { New-Object System.Drawing.Icon $ico } else { [System.Drawing.SystemIcons]::Application }
$icon.Text = 'Open Cruise Control'; $icon.Visible = $true
$IdleIcon = $icon.Icon
# The live sign: the same icon with a coloured dot in its corner, made once from the icon itself.
function New-DotIcon($base, [int]$r, [int]$g, [int]$b) {
    try {
        $bmp = $base.ToBitmap(); $gr = [System.Drawing.Graphics]::FromImage($bmp)
        $gr.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $w = $bmp.Width; $d = [int][math]::Max(6, $w * 0.5)
        $gr.FillEllipse([System.Drawing.Brushes]::Black, $w - $d - 1, $w - $d - 1, $d + 1, $d + 1)
        $gr.FillEllipse((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, $r, $g, $b))), $w - $d, $w - $d, $d - 1, $d - 1)
        $gr.Dispose(); [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    } catch { $base }
}
$Dots = @{ working = (New-DotIcon $IdleIcon 255 0 200); pulse = (New-DotIcon $IdleIcon 110 0 90)
           waiting = (New-DotIcon $IdleIcon 255 176 0); problem = (New-DotIcon $IdleIcon 255 40 40) }

function Open-Page { Start-Process (Join-Path $Kit 'Open-Cruise-Control.bat') -WindowStyle Minimized }
function Open-Terminal([switch]$Voice) { Start-Process $PsExe -ArgumentList ("-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Oa 'console.ps1')`"" + $(if ($Voice) { ' -Voice' } else { '' })) -WorkingDirectory $Oa }
# A script of the kit in its own terminal window (it asks its questions there). Args are already quoted.
function Start-KitTerminal([string]$Script, [string]$ArgLine = '') {
    Start-Process $PsExe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Oa $Script)`" $ArgLine" -WorkingDirectory $Oa
}
function Quote([string]$t) { '"' + (($t -replace '[\r\n]+', ' ') -replace '"', "'") + '"' }

# ---- dark menu: OCC's colours (near-black, cyan text, magenta highlight), Share Tech Mono if installed ------------
$Fg = [System.Drawing.Color]::FromArgb(255, 0, 240, 255); $Bg = [System.Drawing.Color]::FromArgb(255, 12, 12, 20)
$Hi = [System.Drawing.Color]::FromArgb(255, 70, 0, 80)
$fam = if (@([System.Drawing.FontFamily]::Families | ForEach-Object { $_.Name }) -contains 'Share Tech Mono') { 'Share Tech Mono' } else { 'Consolas' }
$MenuFont = New-Object System.Drawing.Font($fam, 9.5)
try {
    if (-not ('OccMenuColors' -as [type])) {
        Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @"
using System.Drawing; using System.Windows.Forms;
public class OccMenuColors : ProfessionalColorTable {
    static Color bg = Color.FromArgb(12, 12, 20), hi = Color.FromArgb(70, 0, 80), line = Color.FromArgb(0, 90, 110);
    public override Color ToolStripDropDownBackground { get { return bg; } }
    public override Color ImageMarginGradientBegin { get { return bg; } }
    public override Color ImageMarginGradientMiddle { get { return bg; } }
    public override Color ImageMarginGradientEnd { get { return bg; } }
    public override Color MenuItemSelected { get { return hi; } }
    public override Color MenuItemSelectedGradientBegin { get { return hi; } }
    public override Color MenuItemSelectedGradientEnd { get { return hi; } }
    public override Color MenuItemBorder { get { return Color.FromArgb(255, 0, 200); } }
    public override Color MenuBorder { get { return line; } }
    public override Color SeparatorDark { get { return line; } }
    public override Color SeparatorLight { get { return bg; } }
    public override Color CheckBackground { get { return hi; } }
    public override Color CheckSelectedBackground { get { return hi; } }
}
"@
    }
    $Renderer = New-Object System.Windows.Forms.ToolStripProfessionalRenderer (New-Object OccMenuColors)
} catch { $Renderer = $null }
function Set-Look($strip) {
    if ($Renderer) { $strip.Renderer = $Renderer }
    $strip.BackColor = $Bg; $strip.ForeColor = $Fg; $strip.Font = $MenuFont
}
function Add-Item($parent, [string]$text, [scriptblock]$click = $null) {
    $it = New-Object System.Windows.Forms.ToolStripMenuItem $text
    $it.ForeColor = $Fg
    if ($click) { $it.add_Click($click) }
    $coll = if ($parent -is [System.Windows.Forms.ToolStripMenuItem]) { $parent.DropDownItems } else { $parent.Items }
    $null = $coll.Add($it)
    if ($parent -is [System.Windows.Forms.ToolStripMenuItem]) { Set-Look $parent.DropDown }
    $it
}
function Add-Sep($parent) { $coll = if ($parent -is [System.Windows.Forms.ToolStripMenuItem]) { $parent.DropDownItems } else { $parent.Items }; $null = $coll.Add((New-Object System.Windows.Forms.ToolStripSeparator)) }
function Add-Note($parent, [string]$text) { $it = Add-Item $parent $text; $it.Enabled = $false; $it }
function Add-Box($parent, [scriptblock]$onEnter) {
    $tb = New-Object System.Windows.Forms.ToolStripTextBox
    $tb.BackColor = [System.Drawing.Color]::FromArgb(255, 24, 24, 40); $tb.ForeColor = $Fg; $tb.Font = $MenuFont
    $tb.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle; $tb.AutoSize = $false; $tb.Width = 260
    $tb.Tag = $onEnter                              # the handler reads its action from the box itself (no closure)
    $tb.add_KeyDown({ param($sender, $e)
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
            $e.SuppressKeyPress = $true; $t = $sender.Text.Trim(); $sender.Text = ''; $act = $sender.Tag; $menu.Close()
            if ($t -and $act) { & $act $t }
        }
    })
    $coll = if ($parent -is [System.Windows.Forms.ToolStripMenuItem]) { $parent.DropDownItems } else { $parent.Items }
    $null = $coll.Add($tb); $tb
}

$menu = New-Object System.Windows.Forms.ContextMenuStrip
Set-Look $menu
$miHead = Add-Note $menu 'Open Cruise Control'
$miNow = Add-Note $menu '...'; $miNow.Visible = $false
$miNowStop = Add-Item $menu '   Stop'; $miNowStop.Visible = $false
$miNowLog = Add-Item $menu '   Show log'; $miNowLog.Visible = $false
$miPage = Add-Note $menu '...'
$miModel = Add-Note $menu '...'
$miAgent = Add-Note $menu '...'
$miRestart = Add-Note $menu '...'
Add-Sep $menu
$null = Add-Note $menu 'Ask OCC (type, then Enter):'
$tbAsk = Add-Box $menu { param($t) Start-KitTerminal 'console.ps1' ('-Task ' + (Quote $t)); Log "asked from the tray: $t" }
$miOpen = Add-Item $menu 'Open OCC'; $miOpen.Font = New-Object System.Drawing.Font($MenuFont, [System.Drawing.FontStyle]::Bold)
$miTerm = Add-Item $menu 'Open in a terminal (no browser)'
$miTalk = Add-Item $menu 'Talk to OCC (terminal with voice)'
$miStop = Add-Item $menu 'Stop the running task'
Add-Sep $menu
$miQuick = Add-Item $menu 'Quick tasks'
$miApps = Add-Item $menu 'Portable apps'
$miTools = Add-Item $menu 'Tools'
$miRecent = Add-Item $menu 'Recent tasks'
Add-Sep $menu
$miSet = Add-Item $menu 'Settings'
$miEngine = Add-Item $miSet 'Start the model engine'
$miUpdate = Add-Item $miSet 'Check for updates'
$miCitrix = Add-Item $miSet 'Citrix and remote desktops'
$miAuto = Add-Item $miSet 'Start at sign-in'
$miLogs = Add-Item $miSet 'Open the logs folder'
$miExit = Add-Item $menu 'Exit (the icon only; OCC keeps running)'
$icon.ContextMenuStrip = $menu
$script:runs = @()

function Update-Status {
    try { $s = Get-OccStatus } catch { Log "status failed: $($_.Exception.Message)"; return }
    Invoke-Watchdog $s
    $miHead.Text = "Open Cruise Control $($s.Version)"
    $miPage.Text = "Page: $(if ($s.Page) { 'open' } else { 'closed' })"
    $miModel.Text = "Model engine: $(if ($s.Ollama) { 'ready' } else { 'not running' })"
    $script:runs = @($s.AgentRuns)
    $task = if ($script:runs) { $script:runs[0].Task -replace '\s+', ' ' } else { '' }
    $miAgent.Text = if ($task) { 'Working on: ' + $task.Substring(0, [math]::Min(50, $task.Length)) } else { 'Agent: idle' }
    $miStop.Enabled = [bool]$script:runs
    $miRestart.Visible = [bool]$s.RestartReason
    if ($s.RestartReason) { $miRestart.Text = "Windows is waiting to restart ($($s.RestartReason))" }
    $miAuto.Checked = Test-Path $Lnk
    $miEngine.Enabled = -not $s.Ollama
    $miEngine.Text = if ($s.Ollama) { 'Model engine is running' } else { 'Start the model engine' }
    $script:tip = "$(if ($s.RestartReason) { ', restart pending' })$(if (-not $s.Ollama) { ', model engine off' })"
    Update-Busy
}

# ---- busy sign: what the running task is doing now, from its own log (every 3 seconds; cheap: no process list) -----
$AgentLogs = Join-Path $Logs 'agent'
function Get-ActiveRun {
    # The newest run that is still going: no state.json yet, and its log written to in the last 30 minutes.
    if (-not (Test-Path $AgentLogs)) { return $null }
    Get-ChildItem $AgentLogs -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 4 | Where-Object {
        $ev = Join-Path $_.FullName 'events.jsonl'
        (-not (Test-Path (Join-Path $_.FullName 'state.json'))) -and (Test-Path $ev) -and ((Get-Date) - (Get-Item $ev).LastWriteTime).TotalMinutes -lt 30
    } | Select-Object -First 1
}
# The step a run is on, in a few plain words, from the end of its events.jsonl. '' when it has finished.
function Get-RunStep([string]$Dir) {
    $f = Join-Path $Dir 'events.jsonl'
    $all = @(Get-Content $f -Encoding UTF8 -ErrorAction SilentlyContinue)
    $n = @($all | Where-Object { $_ -match '"kind":\s*"act"' }).Count
    for ($i = $all.Count - 1; $i -ge [math]::Max(0, $all.Count - 15); $i--) {
        $e = try { $all[$i] | ConvertFrom-Json } catch { $null }
        if (-not $e) { continue }
        $t = ([string]$e.text -replace '\s+', ' ').Trim()
        switch ([string]$e.kind) {
            'act' { return "step ${n}: $t" }
            'ask' { return "waiting for your answer: $t" }
            'approve' { return "waiting for your OK: $t" }
            { $_ -in 'done', 'end', 'gave_up', 'stopped' } { return '' }
            'start' { return 'starting' }
            default { return "step $($n + 1): working out what to do next" }
        }
    }
    'working'
}
$script:busy = ''; $script:tip = ''; $script:state = ''; $script:pulse = $false; $script:seen = @{}; $script:liveDir = ''
# now.json (occ_agent.py IO.write_now): step, total, label, state (working | waiting | done | problem), started, request.
function Read-Now([string]$Dir) {
    $f = Join-Path $Dir 'now.json'
    if (Test-Path $f) { try { return (Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { } }
    $null
}
function Format-Since([string]$t) {
    $d = try { (Get-Date) - [datetime]$t } catch { return '' }
    if ($d.TotalHours -ge 1) { '{0}h {1:00}m' -f [int][math]::Floor($d.TotalHours), $d.Minutes } else { '{0}:{1:00}' -f [int][math]::Floor($d.TotalMinutes), $d.Seconds }
}
function Update-Busy {
    $run = try { Get-ActiveRun } catch { $null }
    $now = $null; $state = ''; $step = ''
    if ($run) {
        $script:liveDir = $run.FullName
        $now = Read-Now $run.FullName
        if ($now) {
            $state = [string]$now.state
            $n = if ($now.total) { "step $($now.step) of $($now.total)" } else { "step $($now.step)" }
            $step = "$n, $(Format-Since $now.started): $(([string]$now.label -replace '\s+', ' ').Trim())"
            if ($state -eq 'waiting') { $step = "waiting for you, $(Format-Since $now.started): $(([string]$now.label -replace '\s+', ' ').Trim())" }
        } else {
            $step = try { Get-RunStep $run.FullName } catch { 'working' }    # an older run with no now.json
            $state = if ($step -like 'waiting*') { 'waiting' } elseif ($step) { 'working' } else { '' }
        }
        if ($state -in 'done', 'problem') { $step = '' }
    } elseif ($script:liveDir) {
        $now = Read-Now $script:liveDir                                    # the run just ended: how?
        $state = if ($now -and $now.state -eq 'problem') { 'problem' } else { 'done' }
    }
    # a balloon only when the state changes, once per run and state
    if ($state -ne $script:state) {
        $key = "$script:liveDir|$state"
        if ($script:state -and $state -and -not $script:seen[$key]) {
            $script:seen[$key] = $true
            $req = if ($now -and $now.request) { ([string]$now.request -replace '\s+', ' ').Trim() } else { 'the task' }
            if ($req.Length -gt 80) { $req = $req.Substring(0, 80) + '...' }
            $lab = if ($now) { ([string]$now.label -replace '\s+', ' ').Trim() } else { '' }
            switch ($state) {
                'waiting' { Show-Balloon "Waiting for you: $lab" }
                'done'    { Show-Balloon "Done: $req" }
                'problem' { Show-Balloon "Stopped with a problem: $req. $lab" }
            }
        }
        $script:state = $state
    }
    if ($state -eq 'done' -and -not $run) { $script:liveDir = ''; $script:state = ''; $state = '' }
    $icon.Icon = switch ($state) {
        'working' { $script:pulse = -not $script:pulse; if ($script:pulse) { $Dots.working } else { $Dots.pulse } }
        'waiting' { $Dots.waiting }
        'problem' { $Dots.problem }
        default   { $IdleIcon }
    }
    $script:busy = $step
    foreach ($m in $miNow, $miNowStop, $miNowLog) { $m.Visible = [bool]$run }
    if ($step) { $miNow.Text = 'Now: ' + $step.Substring(0, [math]::Min(90, $step.Length)) }
    $t = "OCC: $(if ($step) { $step } elseif ($state -eq 'problem') { 'a task stopped with a problem' } elseif ($script:runs) { 'working' } else { 'idle' })$script:tip"
    $icon.Text = $t.Substring(0, [math]::Min(63, $t.Length))
}

# ---- recent tasks, the model engine, updates ---------------------------------------------------------------------
function Update-Recent {
    $miRecent.DropDownItems.Clear()
    $done = @(Get-ChildItem $AgentLogs -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 15 |
              Where-Object { Test-Path (Join-Path $_.FullName 'state.json') } | Select-Object -First 6)
    if (-not $done) { $null = Add-Note $miRecent '(none yet)'; return }
    foreach ($d in $done) {
        $st = try { Get-Content (Join-Path $d.FullName 'state.json') -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null }
        if (-not $st) { continue }
        $req = ([string]$st.task -replace '\s+', ' ').Trim(); if ($req.Length -gt 50) { $req = $req.Substring(0, 50) + '...' }
        $item = Add-Item $miRecent "$($st.outcome): $req"
        $item.Tag = ([string]$st.answer -replace '\s+', ' ').Trim()
        $item.add_Click({ param($sender) $a = [string]$sender.Tag; Show-Balloon $(if ($a) { $a.Substring(0, [math]::Min(250, $a.Length)) } else { '(no answer recorded)' }) })
    }
}
$UpdCache = Join-Path $Logs 'update.json'
function Start-UpdateCheck {
    $script:updT0 = Get-Date
    Start-Process $PsExe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Oa 'update.ps1')`" -Check -Force" -WindowStyle Hidden
    $script:updWait = 0
    $updTick = New-Object System.Windows.Forms.Timer; $updTick.Interval = 3000
    $updTick.add_Tick({
        $script:updWait++
        $u = if (Test-Path $UpdCache) { try { Get-Content $UpdCache -Raw | ConvertFrom-Json } catch { $null } }
        $fresh = $u -and $u.checked -and ([datetime]$u.checked) -ge $script:updT0.AddSeconds(-5)
        if ($fresh -or $script:updWait -ge 20) {
            $this.Stop(); $this.Dispose()
            if (-not $fresh) { Show-Balloon "Couldn't check for updates just now."; return }
            if ($u.newer) { Show-Balloon "Version $($u.remote) is out (this is $($u.local)). Open OCC: it updates from Settings > Updates." }
            elseif ($u.ok) { Show-Balloon "Up to date (version $($u.local))." } else { Show-Balloon "Couldn't check for updates: $($u.message)" }
        }
    })
    $updTick.Start()
}
# ---- watchdog: the model engine stopping, and the models' drive filling up ----------------------------------------
$script:wasUp = $null; $script:lastRestart = [datetime]::MinValue
function Invoke-Watchdog($s) {
    if ($script:wasUp -and -not $s.Ollama -and ((Get-Date) - $script:lastRestart).TotalMinutes -ge 10) {
        $script:lastRestart = Get-Date                                  # it was running and stopped: a crash, not a choice
        $ok = try { Start-KitModelEngine } catch { $false }
        $m = if ($ok) { 'The model engine (Ollama) had stopped; it has been started again.' } else { 'The model engine (Ollama) stopped and would not start again. Open OCC to see why.' }
        Log $m; Show-Balloon $m
        if (-not $ok) { Send-TrayNotice 'OCC model engine is down' $m }
        $s.Ollama = $ok
    }
    $script:wasUp = $s.Ollama
}
function Get-ModelsDir {
    foreach ($d in $env:OLLAMA_MODELS, [Environment]::GetEnvironmentVariable('OLLAMA_MODELS', 'User'), (Join-Path $Kit 'models\ollama'), (Join-Path $env:USERPROFILE '.ollama\models')) {
        if ($d -and (Test-Path $d)) { return $d }
    }
}
function Invoke-DiskCheck {                                             # once a day; under 10 GB free on the models' drive
    $st = Read-State; $today = (Get-Date).ToString('yyyy-MM-dd')
    if ($st.PSObject.Properties['disk'] -and $st.disk -eq $today) { return $null }
    $dir = Get-ModelsDir; if (-not $dir) { return $null }
    $drv = New-Object IO.DriveInfo ([IO.Path]::GetPathRoot((Resolve-Path $dir).Path))
    $st | Add-Member -NotePropertyName disk -NotePropertyValue $today -Force; Save-State $st
    $gb = [math]::Round($drv.AvailableFreeSpace / 1GB, 1)
    if ($gb -ge 10) { return $null }
    $m = "Only $gb GB free on $($drv.Name) (where OCC's models are). Downloads and model updates may fail; free some space."
    Log $m; Send-TrayNotice 'Low disk space for OCC' $m; $m
}
# ---- Quick tasks, Portable apps, Tools (rebuilt each time the menu opens; cheap) ---------------------------------
function Start-Journey([string]$Id) { Start-KitTerminal 'ask.ps1' "-Journey $Id"; Log "quick task: $Id" }
function Update-Quick {
    $miQuick.DropDownItems.Clear()
    $null = Add-Item $miQuick 'Tune up this PC (as administrator)' { Start-Process $PsExe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Oa 'admin-task.ps1')`" -Task `"Tune up this PC`"" -WorkingDirectory $Oa; Log 'quick task: tune-up (admin)' }
    $null = Add-Item $miQuick 'Assess this PC' { Start-Journey 'assess-pc' }
    $null = Add-Item $miQuick 'Survey nearby Wi-Fi' { Start-Journey 'wifi-survey' }
    $null = Add-Item $miQuick 'Explain the screenshot on the clipboard' { Start-Journey 'screenshot' }
    $taught = @(try { Get-KitJourneys $Oa | Where-Object { Test-TaughtReplay $_ } } catch { @() })
    if ($taught) {
        Add-Sep $miQuick
        $null = Add-Note $miQuick 'Taught tasks (how far each is trusted):'
        foreach ($j in $taught | Select-Object -First 15) {
            $lvl = try { (Get-TrustLevel -Journey $j -LogFile (Join-Path $Logs 'journeys.jsonl')).Level } catch { 'watch' }
            $it = Add-Item $miQuick "[$lvl] $($j.title)"
            $it.Tag = [string]$j.id
            $it.add_Click({ param($sender) Start-Journey ([string]$sender.Tag) })
        }
    }
}
$AppsCache = Join-Path $Logs 'portable-apps.json'
function Start-App($app) {
    if (-not (Test-Path $app.exe)) { Show-Balloon "Not found: $($app.exe)"; return }
    Start-Process $app.exe -WorkingDirectory (Split-Path $app.exe -Parent); Log "started $($app.name)"
    $st = Read-State
    $recent = @(@($app.exe) + @(@($st.apps_recent) | Where-Object { $_ -and $_ -ne $app.exe }) | Select-Object -First 5)
    $st | Add-Member -NotePropertyName apps_recent -NotePropertyValue $recent -Force; Save-State $st
}
function Update-Apps([switch]$Fresh) {
    $miApps.DropDownItems.Clear()
    $apps = @(try { Get-PortableApps -Cache $AppsCache -Fresh:$Fresh } catch { @() })
    $script:apps = $apps
    if (-not $apps) {
        $null = Add-Note $miApps '(none found: put PortableApps on the kit''s drive,'
        $null = Add-Note $miApps ' or list folders in settings.json "portable_apps")'
        $null = Add-Item $miApps 'Look again' { Update-Apps -Fresh }
        return
    }
    $null = Add-Note $miApps 'Find an app (type, then Enter):'
    $null = Add-Box $miApps { param($t)
        $hit = @($script:apps | Where-Object { $_.name -like "*$t*" }) | Sort-Object { -not ($_.name -like "$t*") }, name | Select-Object -First 1
        if ($hit) { Start-App $hit } else { Show-Balloon "No portable app matches '$t'." }
    }
    $recent = @((Read-State).apps_recent | Where-Object { $_ })
    $rec = @(foreach ($e in $recent) { $apps | Where-Object { $_.exe -eq $e } | Select-Object -First 1 })
    if ($rec) {
        Add-Sep $miApps
        foreach ($a in $rec) { $it = Add-Item $miApps $a.name; $it.Tag = $a; $it.add_Click({ param($sender) Start-App $sender.Tag }) }
    }
    Add-Sep $miApps
    foreach ($g in $apps | Group-Object category | Sort-Object Name) {
        $cat = Add-Item $miApps "$($g.Name) ($($g.Count))"
        foreach ($a in $g.Group | Sort-Object name) { $it = Add-Item $cat $a.name; $it.Tag = $a; $it.add_Click({ param($sender) Start-App $sender.Tag }) }
    }
    Add-Sep $miApps
    $null = Add-Item $miApps 'Look again for new apps' { Update-Apps -Fresh; Show-Balloon "Found $(@($script:apps).Count) portable app(s)." }
}
function Update-Tools {
    $miTools.DropDownItems.Clear()
    $null = Add-Item $miTools 'Inventory this PC''s hardware' { Start-Journey 'hw-inventory' }
    $null = Add-Item $miTools 'Find the devices on this network' { Start-Journey 'network-survey' }
    $null = Add-Item $miTools 'Install a command-line tool...' { Start-Journey 'get-tool' }     # ask.ps1 asks which
    $null = Add-Item $miTools 'Open the kit folder' { Start-Process explorer.exe $Kit }
}
# ---- Settings > Citrix and remote desktops (the same settings.json "citrix" the page's Settings card writes) ---------
function Get-CitrixMode {
    $c = try { (Get-Content (Join-Path $Oa 'settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json).citrix } catch { $null }
    if ($c -and $c.mode -in 'auto', 'on', 'off') { [string]$c.mode } else { 'auto' }
}
function Set-CitrixMode([string]$Mode) {
    $f = Join-Path $Oa 'settings.json'
    $all = if (Test-Path $f) { Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{} }
    $c = if ($all.PSObject.Properties['citrix'] -and $all.citrix) { $all.citrix } else { [pscustomobject]@{ shared = ''; inside = '' } }
    $c | Add-Member -NotePropertyName mode -NotePropertyValue $Mode -Force
    $all | Add-Member -NotePropertyName citrix -NotePropertyValue $c -Force
    [IO.File]::WriteAllText($f, ($all | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
    Log "Citrix mode: $Mode"
}
function Update-Citrix {
    $miCitrix.DropDownItems.Clear(); $m = Get-CitrixMode
    foreach ($o in @(@('auto', 'Auto (when a Citrix or remote window is in front)'), @('on', 'Always on'), @('off', 'Off'))) {
        $it = Add-Item $miCitrix $o[1]; $it.Checked = ($m -eq $o[0]); $it.Tag = $o[0]
        $it.add_Click({ param($sender) Set-CitrixMode ([string]$sender.Tag); Show-Balloon "Citrix mode: $([string]$sender.Tag). The shared folder is set on the page (Settings)." })
    }
}
# ---- load the model at start, so the first task doesn't wait for it (a hidden process; the tray stays responsive) ---
function Start-Preload {
    try {
        $py = Get-KitPython; if (-not $py) { return }
        $ag = try { (Get-Content (Join-Path $Oa 'settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json).agent } catch { $null }
        $a = "-X utf8 `"$(Join-Path $Oa 'agent\occ_agent.py')`" --warm"
        if ($ag -and $ag.model) { $a += " --model `"$($ag.model)`"" }
        if ($ag -and $ag.context) { $a += " --ctx $([int]$ag.context)" }
        Start-Process $py -ArgumentList $a -WindowStyle Hidden -WorkingDirectory $Oa
        Log 'loading the model in the background'
    } catch { Log "preload: $($_.Exception.Message)" }
}

function Show-Balloon([string]$text) { if ($text) { $icon.ShowBalloonTip(15000, 'Open Cruise Control', $text, [System.Windows.Forms.ToolTipIcon]::Info) } }

$miOpen.add_Click({ Open-Page })
$icon.add_MouseUp({ param($sender, $e)          # a left click opens the menu too (WinForms only does that for a right click)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
        try { [System.Windows.Forms.NotifyIcon].GetMethod('ShowContextMenu', [Reflection.BindingFlags]'Instance,NonPublic').Invoke($icon, $null) } catch { }
    }
})
$miNowStop.add_Click({ if ($script:liveDir) { New-Item -ItemType File -Force (Join-Path $script:liveDir 'stop') | Out-Null; Log "stop asked: $script:liveDir"; Show-Balloon 'Asked the running task to stop.' } })
$miNowLog.add_Click({ if ($script:liveDir) { $f = Join-Path $script:liveDir 'events.jsonl'; if (Test-Path $f) { Start-Process notepad.exe $f } else { Start-Process explorer.exe $script:liveDir } } })
$miTerm.add_Click({ Open-Terminal })
$miTalk.add_Click({ Open-Terminal -Voice })
$miEngine.add_Click({ $ok = try { Start-KitModelEngine } catch { $false }; Show-Balloon $(if ($ok) { 'The model engine is running.' } else { 'The model engine would not start. Open OCC to see why.' }); Update-Status })
$miUpdate.add_Click({ Show-Balloon 'Checking for a newer version...'; Start-UpdateCheck })
$miLogs.add_Click({ Start-Process explorer.exe $Logs })
$menu.add_Opening({ Update-Recent; Update-Quick; Update-Apps; Update-Tools; Update-Citrix; if ($script:state -eq 'problem') { $script:liveDir = ''; $script:state = '' }; Update-Busy })
$miStop.add_Click({ foreach ($r in $script:runs) { New-Item -ItemType File -Force (Join-Path $r.Dir 'stop') | Out-Null; Log "stop asked: $($r.Task)" }; Show-Balloon 'Asked the running task to stop.' })
$miAuto.add_Click({ if (Test-Path $Lnk) { Remove-Item $Lnk -Force; Log 'Start at sign-in: off' } else { Install-Shortcut }; Update-Status })
$miExit.add_Click({ [System.Windows.Forms.Application]::ExitThread() })

Log "running (pid $PID)"
Update-Status
try { if ((Get-OccStatus).Ollama) { Start-Preload } } catch { }
Show-Balloon (Invoke-RestartCheck)
Show-Balloon (Invoke-DiskCheck)
# Smart App Control on (enforcement) will block this unsigned copy: say so once at startup, not every tick.
try { $sac = (Get-OccStatus).SmartAppControl; if ($sac.Enforcing) { Log "Smart App Control: $($sac.Message)"; Show-Balloon $sac.Message } } catch { }
$tick = New-Object System.Windows.Forms.Timer; $tick.Interval = 60000
$script:n = 0
$tick.add_Tick({
    Update-Status
    if ((++$script:n % 5) -eq 0) { Show-Balloon (Invoke-RestartCheck); Show-Balloon (Invoke-DiskCheck) }   # every 5 minutes
})
$tick.Start()
$script:tgErr = ''
$tgTick = New-Object System.Windows.Forms.Timer; $tgTick.Interval = 10000
$tgTick.add_Tick({
    $tgTick.Stop()
    try { $n = Invoke-TgDoorman; if ($n) { Log "Telegram: answered $n message(s)" }; $script:tgErr = '' }
    catch { $e = $_.Exception.Message; if ($e -ne $script:tgErr) { Log "Telegram: $e" }; $script:tgErr = $e }   # each new error once
    finally { $tgTick.Start() }
})
$tgTick.Start()
$busyTick = New-Object System.Windows.Forms.Timer; $busyTick.Interval = 2000      # the live sign (now.json)
$busyTick.add_Tick({ try { Update-Busy } catch { } })
$busyTick.Start()
try { [System.Windows.Forms.Application]::Run() }
finally { $icon.Visible = $false; $icon.Dispose(); Log 'stopped'; $mutex.ReleaseMutex() }
