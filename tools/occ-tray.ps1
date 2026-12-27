<#
  occ-tray.ps1 - Open Cruise Control's tray icon: starts at sign-in, shows how OCC is doing, opens it. No admin.
    occ-tray.bat              set it up: run now and at every sign-in (a shortcut in your Startup folder)
    occ-tray.bat run          just run now           occ-tray.bat uninstall    stop it and remove the shortcut
    occ-tray.bat check        the restart check once (what the icon does every 5 minutes), printed here
  The menu: what OCC is doing (page, model engine, agent, a pending Windows restart), Open OCC (the page in your
  browser; also a double-click), Open in a terminal (no browser needed: openadapt\console.ps1), Stop the running task,
  Recent tasks (their answers), Start the model engine, Check for updates, Open the logs folder, Start at sign-in, Exit.
  Busy sign: while a task runs, the icon carries a cyan dot and its tooltip and menu say the step it is on, read from
  the run's own log every 3 seconds (asked 2026-12-21).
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
. (Join-Path $Oa 'tg-doorman.ps1')     # answers the Telegram bot while away mode is off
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
function Send-Phone([string]$title, [string]$body) {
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
        Send-Phone 'OCC is back after a restart' $body; $msg = $body; Log $body
        $st.warned = ''
    }
    if ($bootKey) { $st.boot = $bootKey }
    $why = Get-RestartPending
    if ($why -match 'Windows' -and $st.warned -ne $bootKey) {      # Update/servicing restart on their own; file renames alone wait for you
        $body = "Windows is waiting to restart ($why). When it does, anything OCC is running stops, and nothing of OCC runs until you sign in again. You'll get an 'OCC is back' message after."
        Send-Phone 'Windows restart coming' $body; $msg = $body; Log $body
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
# The busy sign: the same icon with a cyan dot in its corner, made once from the icon itself.
function New-BusyIcon($base) {
    try {
        $bmp = $base.ToBitmap(); $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $w = $bmp.Width; $r = [int][math]::Max(6, $w * 0.5)
        $g.FillEllipse([System.Drawing.Brushes]::Black, $w - $r - 1, $w - $r - 1, $r + 1, $r + 1)
        $g.FillEllipse((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 0, 240, 255))), $w - $r, $w - $r, $r - 1, $r - 1)
        $g.Dispose(); [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    } catch { $base }
}
$BusyIcon = New-BusyIcon $IdleIcon

function Open-Page { Start-Process (Join-Path $Kit 'Open-Cruise-Control.bat') -WindowStyle Minimized }
function Open-Terminal([switch]$Voice) { Start-Process $PsExe -ArgumentList ("-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Oa 'console.ps1')`"" + $(if ($Voice) { ' -Voice' } else { '' })) -WorkingDirectory $Oa }

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$miHead = $menu.Items.Add('Open Cruise Control'); $miHead.Enabled = $false
$miPage = $menu.Items.Add('...'); $miPage.Enabled = $false
$miModel = $menu.Items.Add('...'); $miModel.Enabled = $false
$miAgent = $menu.Items.Add('...'); $miAgent.Enabled = $false
$miNow = $menu.Items.Add('...'); $miNow.Enabled = $false; $miNow.Visible = $false
$miRestart = $menu.Items.Add('...'); $miRestart.Enabled = $false
$null = $menu.Items.Add('-')
$miOpen = $menu.Items.Add('Open OCC'); $miOpen.Font = New-Object System.Drawing.Font($miOpen.Font, [System.Drawing.FontStyle]::Bold)
$miTerm = $menu.Items.Add('Open in a terminal (no browser)')
$miTalk = $menu.Items.Add('Talk to OCC (terminal with voice)')
$miStop = $menu.Items.Add('Stop the running task')
$miRecent = New-Object System.Windows.Forms.ToolStripMenuItem 'Recent tasks'; $null = $menu.Items.Add($miRecent)
$null = $menu.Items.Add('-')
$miEngine = $menu.Items.Add('Start the model engine')
$miUpdate = $menu.Items.Add('Check for updates')
$miLogs = $menu.Items.Add('Open the logs folder')
$null = $menu.Items.Add('-')
$miAuto = $menu.Items.Add('Start at sign-in'); $miAuto.CheckOnClick = $false
$miExit = $menu.Items.Add('Exit (the icon only; OCC keeps running)')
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
$script:busy = ''; $script:tip = ''
function Update-Busy {
    $run = try { Get-ActiveRun } catch { $null }
    $step = if ($run) { try { Get-RunStep $run.FullName } catch { 'working' } } else { '' }
    if ($step -ne $script:busy) {
        $icon.Icon = if ($step) { $BusyIcon } else { $IdleIcon }
        $script:busy = $step
    }
    $miNow.Visible = [bool]$step
    if ($step) { $miNow.Text = 'Now: ' + $step.Substring(0, [math]::Min(90, $step.Length)) }
    $t = "OCC: $(if ($step) { $step } elseif ($script:runs) { 'working' } else { 'idle' })$script:tip"
    $icon.Text = $t.Substring(0, [math]::Min(63, $t.Length))
}

# ---- recent tasks, the model engine, updates ---------------------------------------------------------------------
function Update-Recent {
    $miRecent.DropDownItems.Clear()
    $done = @(Get-ChildItem $AgentLogs -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 15 |
              Where-Object { Test-Path (Join-Path $_.FullName 'state.json') } | Select-Object -First 6)
    if (-not $done) { $x = $miRecent.DropDownItems.Add('(none yet)'); $x.Enabled = $false; return }
    foreach ($d in $done) {
        $st = try { Get-Content (Join-Path $d.FullName 'state.json') -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null }
        if (-not $st) { continue }
        $req = ([string]$st.task -replace '\s+', ' ').Trim(); if ($req.Length -gt 50) { $req = $req.Substring(0, 50) + '...' }
        $item = $miRecent.DropDownItems.Add("$($st.outcome): $req")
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
        if (-not $ok) { Send-Phone 'OCC model engine is down' $m }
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
    Log $m; Send-Phone 'Low disk space for OCC' $m; $m
}
function Show-Balloon([string]$text) { if ($text) { $icon.ShowBalloonTip(15000, 'Open Cruise Control', $text, [System.Windows.Forms.ToolTipIcon]::Info) } }

$miOpen.add_Click({ Open-Page })
$icon.add_DoubleClick({ Open-Page })
$miTerm.add_Click({ Open-Terminal })
$miTalk.add_Click({ Open-Terminal -Voice })
$miEngine.add_Click({ $ok = try { Start-KitModelEngine } catch { $false }; Show-Balloon $(if ($ok) { 'The model engine is running.' } else { 'The model engine would not start. Open OCC to see why.' }); Update-Status })
$miUpdate.add_Click({ Show-Balloon 'Checking for a newer version...'; Start-UpdateCheck })
$miLogs.add_Click({ Start-Process explorer.exe $Logs })
$menu.add_Opening({ Update-Recent; Update-Busy })
$miStop.add_Click({ foreach ($r in $script:runs) { New-Item -ItemType File -Force (Join-Path $r.Dir 'stop') | Out-Null; Log "stop asked: $($r.Task)" }; Show-Balloon 'Asked the running task to stop.' })
$miAuto.add_Click({ if (Test-Path $Lnk) { Remove-Item $Lnk -Force; Log 'Start at sign-in: off' } else { Install-Shortcut }; Update-Status })
$miExit.add_Click({ [System.Windows.Forms.Application]::ExitThread() })

Log "running (pid $PID)"
Update-Status
Show-Balloon (Invoke-RestartCheck)
Show-Balloon (Invoke-DiskCheck)
# Smart App Control on (enforcement) will block this unsigned copy: say so once at startup, not every tick.
try { $sac = (Get-OccStatus).SmartAppControl; if ($sac.Enforcing) { Log "Smart App Control: $($sac.Message)"; Show-Balloon $sac.Message } } catch { }
$tick = New-Object System.Windows.Forms.Timer; $tick.Interval = 60000
$script:n = 0
# An idle update (update.ps1 -Idle) leaves logs\update-notice.json: say once what happened.
function Show-UpdateNotice {
    $f = Join-Path $Logs 'update-notice.json'
    if (-not (Test-Path $f)) { return }
    $n = try { Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return }
    if ($n.seen) { return }
    Show-Balloon ([string]$n.message)
    $n.seen = $true; [IO.File]::WriteAllText($f, ($n | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
}
Show-UpdateNotice
$tick.add_Tick({
    Show-UpdateNotice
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
$busyTick = New-Object System.Windows.Forms.Timer; $busyTick.Interval = 3000      # the busy sign
$busyTick.add_Tick({ try { Update-Busy } catch { } })
$busyTick.Start()
try { [System.Windows.Forms.Application]::Run() }
finally { $icon.Visible = $false; $icon.Dispose(); Log 'stopped'; $mutex.ReleaseMutex() }
