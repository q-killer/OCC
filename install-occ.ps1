<#
  install-occ.ps1 - install Open Cruise Control on a Windows PC from the internet. No USB stick, no administrator.

  Double-click install-occ.bat next to it, or in an ordinary PowerShell/cmd window (not "Run as administrator"):
      powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\Downloads\install-occ.ps1"
  (Just typing .\install-occ.ps1 is stopped by Windows' signing rule for downloaded scripts; -ExecutionPolicy Bypass
  sets that aside for this one window.)

  Where the kit comes from (first that applies):
      -From <zip file or link>    a link to the kit zip (GitHub, Dropbox, Google Drive, OneDrive/SharePoint, any direct link)
      the folder this script is in, if it is an unpacked kit
      the newest open-cruise-control*.zip in your Downloads folder
  Where it goes:  a kit that's already on this PC, if there is one: the folder the Open Cruise Control icon opens,
  or <drive>:\OCC / <drive>:\fieldkit on any local drive, or %LOCALAPPDATA%\OCC (if it finds more than one, it asks).
  Otherwise %LOCALAPPDATA%\OCC. -Dir <folder> always wins. Running it again updates the kit and keeps your settings,
  tasks, logs and models. Models already in the folder it runs from (models\ollama) are moved over on the same drive,
  or copied from another drive, instead of downloaded again.

  What it downloads (each from the project's own site, checked against its published SHA-256 by setup-platform.ps1):
      Ollama (model engine, about 1.5 GB) and Node.js (for the Microsoft 365 connector)
      Python 3.12 (about 40 MB), by openadapt\setup-openadapt.ps1
      models that fit this PC (1 to 20 GB), from ollama.com
  Seeing and using the screen needs nothing extra: it uses what Windows already has (openadapt\hands.ps1).
  While it works, a page in your browser shows what the kit does and how far along the install is (a file on this
  PC, read by the browser; no server). Then it adds a desktop and Start menu icon and opens the page (Settings shows what's set up).

  Options:
      -Dir <folder>   -From <zip or link>   -Sha256 <hash of the zip>   -Models a,b   -NoModels   -NoPrograms
      -NoEngine   -NoShortcut (no desktop icon, no tray icon)   -NoStart   -NoShow (no slideshow)
      -CheckOnly (only says whether this PC allows it; changes nothing)
  A log of every run is kept in <Dir>\logs\install.log.
#>
[CmdletBinding()]
param(
    [string]$Dir = $(if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'OCC' } else { Join-Path $HOME 'OCC' }),
    [string]$From,
    [string]$Sha256,
    [string[]]$Models,
    [switch]$NoModels,
    [switch]$NoPrograms,
    [switch]$NoEngine,
    [switch]$NoShortcut,
    [switch]$NoStart,
    [switch]$NoShow,
    [switch]$CheckOnly
)
$ErrorActionPreference = 'Stop'
# First, because in a locked-down PowerShell even the lines below would fail with a confusing error.
if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
    Write-Host ("PowerShell on this PC is locked to '$($ExecutionContext.SessionState.LanguageMode)' by the organization (AppLocker or " +
                "Windows Defender Application Control). The kit needs normal PowerShell, and only IT can allow it. Nothing was installed.") -ForegroundColor Red
    exit 1
}
$Models = @($Models | ForEach-Object { $_ -split '[,;\s]+' } | Where-Object { $_ })   # -File passes "a,b" as one string
$ProgressPreference = 'SilentlyContinue'          # Invoke-WebRequest is many times faster without the progress bar
$IsWin = ($PSVersionTable.PSEdition -eq 'Desktop') -or $IsWindows
$Steps = New-Object System.Collections.Generic.List[object]
function Say([string]$m, [string]$c = 'Gray') { Write-Host $m -ForegroundColor $c }
function Step([string]$m) { Write-Host "`n== $m" -ForegroundColor Cyan }
function Done([string]$what, [string]$result) {
    $Steps.Add([pscustomobject]@{ Step = $what; Result = $result })
    $col = if ($result -like 'FAILED*' -or $result -like 'BLOCKED*') { 'Red' } elseif ($result -like 'skipped*') { 'DarkGray' } else { 'Green' }
    Say ("   {0}: {1}" -f $what, $result) $col
}
$script:MadeDir = $null; $script:TmpLog = Join-Path ([IO.Path]::GetTempPath()) "occ-install-$PID.log"
function Stop-Install([string]$why) {
    Say "`n$why" 'Red'
    if ($script:Show) { Write-Show -Finished -Failed $why }
    try { Stop-Transcript | Out-Null } catch { }
    if ($tmpDir -and (Test-Path $tmpDir)) { Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
    # A folder this run created and left empty goes again, so the next run starts clean.
    if ($script:MadeDir -and (Test-Path $script:MadeDir) -and -not @(Get-ChildItem $script:MadeDir -Force).Count) { Remove-Item $script:MadeDir -Force }
    Say "Nothing was installed.$(if (Test-Path $script:TmpLog) { " The log of this run: $script:TmpLog" })" 'Red'; exit 1
}

# ---- the slideshow: a page in the browser that shows what the kit does while it installs -------------------------
# It is a file in the temp folder; this script rewrites progress.js next to it and the page reads it again every second.
$ShowStages = [ordered]@{ check = 'Checking this PC'; kit = 'The kit'; programs = 'Ollama + Node.js'; python = 'Python'; models = 'Models'; icons = 'Icons' }
$script:Show = $null
# The same progress also goes to <kit>\openadapt\logs\installing.json once the kit is in place, so Open Cruise
# Control's own page (opened early, for Telegram) can show it and leaves Ollama, Python and the models to this script.
$script:InstallState = $null
function Start-Show {
    $script:Show = @{ Dir = $null; Stages = [ordered]@{}; Detail = ''; T = 0 }
    foreach ($k in $ShowStages.Keys) { $script:Show.Stages[$k] = [ordered]@{ id = $k; title = $ShowStages[$k]; state = '' } }
    if ($NoShow -or -not ($IsWin -or $env:OCC_SHOW_TEST)) { return }
    try {
        $d = Join-Path ([IO.Path]::GetTempPath()) 'occ-install-show'
        New-Item -ItemType Directory -Force $d | Out-Null
        [IO.File]::WriteAllText((Join-Path $d 'index.html'), (Get-ShowHtml), (New-Object Text.UTF8Encoding($false)))
        $script:Show.Dir = $d
        Write-Show
        if (-not $env:OCC_SHOW_TEST) { Start-Process (Join-Path $d 'index.html') }
    } catch { $script:Show.Dir = $null }
}
function Set-Show([string]$Id, [string]$State, $Pct = $null, [string]$Title = '', [string]$Detail = $null, [string]$Result = '') {
    if (-not $script:Show) { return }
    $st = $script:Show.Stages[$Id]
    if ($State) { $st.state = $State }
    if ($null -ne $Pct) { $st.pct = [int]$Pct } elseif ($State -and $State -ne 'run') { $st.Remove('pct') }
    if ($Title) { $st.title = $Title }
    if ($Result) { $st.result = $Result }
    if ($null -ne $Detail) { $script:Show.Detail = $Detail }
    Write-Show
}
function Write-Show([switch]$Finished, [string]$Failed = '') {
    if (-not $script:Show) { return }
    $script:Show.T++
    $o = [ordered]@{ t = $script:Show.T; dir = $Dir; detail = $script:Show.Detail; finished = [bool]$Finished; failed = $Failed; stages = @($script:Show.Stages.Values) }
    $json = ConvertTo-Json $o -Depth 5 -Compress
    $u8 = New-Object Text.UTF8Encoding($false)
    if ($script:Show.Dir) { try { [IO.File]::WriteAllText((Join-Path $script:Show.Dir 'progress.js'), "window.OCCP = $json;", $u8) } catch { } }
    if ($script:InstallState) {
        $o.pid = $PID
        try { [IO.File]::WriteAllText($script:InstallState, (ConvertTo-Json $o -Depth 5 -Compress), $u8) } catch { }
    }
}
# Open Cruise Control's page for this kit, if it is already open (one copy is enough).
function Test-DoorOpen {
    if (-not $IsWin) { return $false }
    $me = [regex]::Escape((Join-Path $Dir 'openadapt\frontdoor.ps1'))
    try { [bool]@(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" -ErrorAction Stop | Where-Object { $_.CommandLine -match $me }).Count }
    catch { $false }
}

function Get-ShowHtml {
@'
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Installing Open Cruise Control</title>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Orbitron:wght@500;800&family=Share+Tech+Mono&display=swap">
<style>
  :root { --bg:#05060b; --panel:rgba(17,19,34,.82); --line:rgba(130,150,255,.16); --cyan:#00f0ff; --mag:#ff2bd6; --text:#e8eaf6; --dim:#8b8fae;
          --ok:#38ff9c; --warn:#ffcc33; --bad:#ff4d6d; --mono:'Share Tech Mono', Consolas, monospace; --head:'Orbitron', 'Bahnschrift', 'Segoe UI', sans-serif;
          --sans:'Segoe UI Variable Text', 'Segoe UI', system-ui, sans-serif }
  * { box-sizing:border-box }
  html, body { margin:0; height:100%; background:var(--bg); color:var(--text); font:16px/1.5 var(--sans); overflow:hidden }
  body { display:grid; grid-template-rows:auto 1fr auto; background:radial-gradient(900px 600px at 10% -10%, rgba(0,240,255,.12), transparent 60%),
         radial-gradient(900px 600px at 100% 110%, rgba(255,43,214,.10), transparent 60%), var(--bg) }
  body::after { content:''; position:fixed; inset:0; pointer-events:none; background:repeating-linear-gradient(0deg, rgba(255,255,255,.02) 0 1px, transparent 1px 3px) }
  header { display:flex; align-items:center; gap:.8rem; padding:1rem 1.6rem }
  header h1 { margin:0; font:800 1rem var(--head); letter-spacing:.22em }
  header h1 b { background:linear-gradient(90deg, var(--cyan), var(--mag)); -webkit-background-clip:text; background-clip:text; color:transparent }
  header .sp { flex:1 } header .v { color:var(--dim); font:.8rem var(--mono) }
  .gauge { width:34px; height:34px }

  /* ---- slides ---- */
  #stage { position:relative; display:grid; place-items:center; padding:0 2rem; min-height:0 }
  .slide { position:absolute; inset:0; display:grid; grid-template-columns:minmax(0, 1fr) minmax(0, 1.1fr); gap:3rem; align-items:center;
           max-width:1180px; margin:0 auto; padding:0 2rem; opacity:0; transform:translateX(30px); transition:opacity .7s, transform .7s; pointer-events:none }
  .slide.on { opacity:1; transform:none; pointer-events:auto }
  .slide .k { font:600 .72rem var(--head); letter-spacing:.3em; color:var(--cyan) }
  .slide h2 { font:800 clamp(1.6rem, 3.2vw, 2.6rem)/1.15 var(--head); margin:.4rem 0 1rem; letter-spacing:.03em }
  .slide p { color:#c4c8e4; font-size:1.08rem; max-width:34rem; margin:.5rem 0 }
  .slide p b { color:var(--text) }
  .vis { position:relative; height:min(52vh, 420px); border:1px solid var(--line); border-radius:16px; background:var(--panel);
         box-shadow:0 20px 60px rgba(0,0,0,.5), inset 0 1px 0 rgba(255,255,255,.05); overflow:hidden }
  .bar { height:28px; display:flex; align-items:center; gap:6px; padding:0 10px; border-bottom:1px solid var(--line); font:.72rem var(--mono); color:var(--dim) }
  .bar i { width:9px; height:9px; border-radius:50%; background:#2a2d48 } .bar span { margin-left:8px }
  .mono { font-family:var(--mono) }

  /* slide 1: the box and the live log */
  .askbox { margin:18px; padding:14px; border:1px solid rgba(0,240,255,.45); border-radius:10px; font-size:1.05rem; min-height:52px; box-shadow:0 0 22px rgba(0,240,255,.15) }
  .typed { display:inline-block; overflow:hidden; white-space:nowrap; border-right:2px solid var(--cyan); width:0; animation:type 2.6s steps(31) .6s forwards, caret .8s step-end infinite }
  @keyframes type { to { width:31ch } } @keyframes caret { 50% { border-color:transparent } }
  .logl { margin:0 18px; font:.86rem/1.9 var(--mono); opacity:0; animation:in .4s forwards }
  .logl .t { color:#575b78; margin-right:.8rem } .c { color:var(--cyan) } .g { color:var(--ok) } .d { color:var(--dim) } .y { color:var(--warn) } .m { color:#ff8be9 }
  @keyframes in { from { opacity:0; transform:translateY(6px) } to { opacity:1; transform:none } }

  /* slide 2: recording an email */
  .win { position:absolute; left:5%; top:46px; width:55%; height:72%; border:1px solid var(--line); border-radius:10px; background:#0b0d1a; overflow:hidden }
  .fld { position:absolute; left:14px; right:14px; height:30px; border:1px solid #2a2d48; border-radius:6px; font:.86rem/28px var(--mono); padding-left:56px; color:var(--text) }
  .fld::before { content:attr(data-l); position:absolute; left:10px; color:var(--dim) }
  .to { top:56px; opacity:0; animation:pop .4s 2.2s forwards } .subj { top:96px }
  @keyframes pop { from { opacity:0; transform:scale(.96) } to { opacity:1; transform:none } }
  .btn { position:absolute; left:14px; top:14px; padding:4px 12px; border:1px solid rgba(0,240,255,.5); border-radius:6px; font:.78rem var(--mono); color:var(--cyan) }
  .send { left:auto; right:14px; top:auto; bottom:14px; color:var(--mag); border-color:rgba(255,43,214,.5) }
  .wait { position:absolute; left:14px; top:62px; font:.78rem var(--mono); color:var(--warn); animation:fadeout .1s 2.2s forwards }
  @keyframes fadeout { to { opacity:0 } }
  .cursor { position:absolute; width:18px; height:18px; left:12%; top:24%; z-index:3; animation:cur 6s ease-in-out infinite }
  @keyframes cur { 0% { left:12%; top:24% } 15% { left:12%; top:24% } 45% { left:40%; top:45% } 70% { left:40%; top:59% } 100% { left:52%; top:85% } }
  .steps { position:absolute; right:3%; top:46px; width:34%; font:.78rem/1.7 var(--mono) }
  .steps div { opacity:0; animation:in .4s forwards; border-bottom:1px solid var(--line); padding:3px 0 }
  .rec { position:absolute; right:16px; top:6px; font:.7rem var(--head); color:var(--bad); letter-spacing:.15em }
  .rec::before { content:''; display:inline-block; width:8px; height:8px; border-radius:50%; background:var(--bad); margin-right:6px; animation:blink 1s steps(2) infinite }
  @keyframes blink { 50% { opacity:.2 } }

  /* slide 3: the locator chain */
  .chain { position:absolute; left:5%; top:46px; width:52%; font:.84rem/1 var(--mono) }
  .chain div { padding:11px 12px; margin:6px 0; border:1px solid var(--line); border-radius:8px; color:var(--dim); animation:try 8s infinite }
  .chain div:nth-child(1) { animation-delay:0s } .chain div:nth-child(2) { animation-delay:.8s } .chain div:nth-child(3) { animation-delay:1.6s }
  .chain div:nth-child(4) { animation-delay:2.4s } .chain div:nth-child(5) { animation-delay:3.2s }
  .chain div.win2 { animation-name:hit }
  @keyframes try { 0%, 9% { border-color:var(--line); color:var(--dim) } 3%, 7% { border-color:var(--bad); color:var(--bad) } }
  @keyframes hit { 0%, 2% { border-color:var(--line) } 3%, 60% { border-color:var(--ok); color:var(--ok); box-shadow:0 0 18px rgba(56,255,156,.25) } 61%, 100% { border-color:var(--line) } }
  .moving { position:absolute; right:5%; top:56px; width:34%; height:70%; border:1px solid var(--line); border-radius:10px; background:#0b0d1a }
  .moving .lbl { position:absolute; font:.82rem var(--mono); color:var(--dim); animation:mv 8s infinite }
  .moving .box { position:absolute; height:26px; width:60%; border:1px solid var(--ok); border-radius:6px; animation:mv2 8s infinite; box-shadow:0 0 14px rgba(56,255,156,.2) }
  @keyframes mv { 0%, 40% { left:12px; top:30px } 50%, 100% { left:12px; top:150px } }
  @keyframes mv2 { 0%, 40% { left:44px; top:26px } 50%, 100% { left:44px; top:146px } }

  /* slide 4: replay timeline */
  .tl { position:absolute; left:8%; right:8%; top:70px }
  .tl .row { display:flex; align-items:center; gap:12px; margin:10px 0; font:.88rem var(--mono); opacity:0; animation:in .4s forwards }
  .tl .dot { width:14px; height:14px; border-radius:50%; flex:0 0 14px }
  .ok .dot { background:var(--ok); box-shadow:0 0 10px var(--ok) } .amb .dot { background:var(--warn); box-shadow:0 0 10px var(--warn) } .ag .dot { background:var(--mag); box-shadow:0 0 10px var(--mag) }

  /* slide 5: in charge */
  .okcard { position:absolute; left:10%; right:10%; top:60px; border:1px solid rgba(255,204,51,.5); border-radius:12px; padding:16px 18px; box-shadow:0 0 30px rgba(255,204,51,.08) }
  .okcard h3 { margin:0 0 6px; font:600 .74rem var(--head); letter-spacing:.2em; color:var(--warn) }
  .pill { display:inline-block; margin:10px 8px 0 0; padding:6px 14px; border-radius:8px; border:1px solid var(--line); font:600 .72rem var(--head); letter-spacing:.1em }
  .pill.go { background:linear-gradient(135deg, var(--cyan), #3aa8ff); color:#00121a; border-color:transparent }
  .keys { position:absolute; left:10%; right:10%; bottom:28px; display:flex; gap:14px; flex-wrap:wrap; font:.85rem var(--mono); color:var(--dim) }
  .keys span { border:1px solid var(--line); border-radius:8px; padding:6px 10px }

  /* slide 6: private */
  .pc { position:absolute; left:50%; top:52%; transform:translate(-50%, -50%); width:170px; height:120px; border:2px solid var(--cyan); border-radius:12px;
        display:grid; place-items:center; font:600 .8rem var(--head); letter-spacing:.15em; box-shadow:0 0 40px rgba(0,240,255,.25) }
  .ring { position:absolute; left:50%; top:52%; width:300px; height:300px; margin:-150px; border:1px dashed rgba(0,240,255,.35); border-radius:50%; animation:spin 30s linear infinite }
  @keyframes spin { to { transform:rotate(360deg) } }
  .orb { position:absolute; font:.78rem var(--mono); color:var(--dim) }
  .net { position:absolute; right:6%; top:8%; font:.8rem var(--mono); color:var(--bad); text-decoration:line-through }

  /* slide 7: trust */
  .ladder { position:absolute; left:10%; right:10%; top:70px; display:flex; flex-direction:column; gap:16px }
  .rung { display:flex; align-items:center; gap:14px; padding:12px 16px; border:1px solid var(--line); border-radius:10px; opacity:.35; animation:lit 6s infinite }
  .rung:nth-child(2) { animation-delay:1.5s } .rung:nth-child(3) { animation-delay:3s }
  @keyframes lit { 0%, 5% { opacity:.35 } 10%, 85% { opacity:1; border-color:var(--line2, rgba(130,150,255,.4)) } 100% { opacity:.35 } }
  .badge { padding:2px 10px; border-radius:999px; border:1px solid; font:600 .62rem var(--head); letter-spacing:.12em }
  .b1 { color:var(--warn); border-color:var(--warn) } .b2 { color:var(--cyan); border-color:var(--cyan) } .b3 { color:var(--ok); border-color:var(--ok) }

  /* slide 8: reading a remote screen */
  .pix { position:absolute; left:8%; right:8%; top:48px; bottom:24px; border-radius:10px; overflow:hidden;
         background:repeating-linear-gradient(90deg, #0d1022 0 6px, #0b0d1c 6px 12px), #0b0d1c; border:1px solid var(--line) }
  .pix .w { position:absolute; font:1rem var(--mono); color:#d9dcf2; filter:blur(.3px) }
  .pix .w::after { content:''; position:absolute; inset:-4px -6px; border:1px solid var(--mag); border-radius:4px; opacity:0; animation:ocr 5s infinite }
  .pix .w:nth-child(2)::after { animation-delay:.5s } .pix .w:nth-child(3)::after { animation-delay:1s } .pix .w:nth-child(4)::after { animation-delay:1.5s }
  @keyframes ocr { 0%, 10% { opacity:0 } 20%, 80% { opacity:1 } 100% { opacity:0 } }
  .scan { position:absolute; left:0; right:0; height:3px; background:linear-gradient(90deg, transparent, var(--cyan), transparent); animation:scan 2.5s linear infinite; box-shadow:0 0 16px var(--cyan) }
  @keyframes scan { from { top:0 } to { top:100% } }

  .dots { position:absolute; bottom:10px; left:50%; transform:translateX(-50%); display:flex; gap:8px; z-index:4 }
  .dots button { width:9px; height:9px; padding:0; border-radius:50%; border:0; background:#2a2d48; cursor:pointer }
  .dots button.on { background:var(--cyan); box-shadow:0 0 10px var(--cyan) }
  .nav { position:absolute; top:50%; z-index:4; background:none; border:1px solid var(--line); color:var(--dim); width:38px; height:38px; border-radius:50%; cursor:pointer; font-size:1rem }
  .nav:hover { color:var(--text); border-color:var(--cyan) } .prev { left:12px } .next { right:12px }

  /* ---- progress ---- */
  footer { padding:1rem 1.6rem 1.3rem; background:rgba(5,6,11,.85); border-top:1px solid var(--line); backdrop-filter:blur(10px) }
  .ptop { display:flex; align-items:baseline; gap:1rem }
  .ptop .what { flex:1; font-size:1.02rem; min-width:0; overflow:hidden; text-overflow:ellipsis; white-space:nowrap }
  .ptop .pct { font:800 1.5rem var(--head); color:var(--cyan); letter-spacing:.05em }
  .track { position:relative; height:10px; border-radius:999px; background:#141628; overflow:hidden; margin:.55rem 0 .7rem; border:1px solid var(--line) }
  .fill { position:absolute; left:0; top:0; bottom:0; width:0; border-radius:999px; background:linear-gradient(90deg, var(--cyan), var(--mag)); box-shadow:0 0 18px rgba(0,240,255,.5); transition:width .8s ease }
  .fill.busy::after { content:''; position:absolute; inset:0; background:linear-gradient(90deg, transparent, rgba(255,255,255,.45), transparent); animation:sheen 1.4s linear infinite }
  @keyframes sheen { from { transform:translateX(-100%) } to { transform:translateX(100%) } }
  .sub { height:4px; border-radius:999px; background:#141628; overflow:hidden; margin:-.3rem 0 .6rem } .sub i { display:block; height:100%; width:0; background:var(--mag); transition:width .8s }
  .chips { display:flex; flex-wrap:wrap; gap:.45rem; font:.8rem var(--mono) }
  .chip { padding:.2rem .6rem; border-radius:999px; border:1px solid var(--line); color:var(--dim) }
  .chip.run { color:var(--cyan); border-color:var(--cyan) } .chip.ok { color:var(--ok); border-color:rgba(56,255,156,.5) }
  .chip.bad { color:var(--bad); border-color:var(--bad) } .chip.skip { opacity:.5 }
  .chip.run::before { content:''; display:inline-block; width:.6em; height:.6em; border:2px solid var(--cyan); border-right-color:transparent; border-radius:50%; margin-right:.35rem; animation:spin .8s linear infinite; vertical-align:-.05em }
  .chip.ok::before { content:'\2713  ' } .chip.bad::before { content:'! ' }
  .detail { color:var(--dim); font:.82rem var(--mono); margin-top:.45rem; min-height:1.2em; white-space:nowrap; overflow:hidden; text-overflow:ellipsis }
  .final { display:none; margin-top:.6rem; padding:.6rem .9rem; border-radius:10px; border:1px solid rgba(56,255,156,.4); background:rgba(56,255,156,.06) }
  .final.bad { border-color:rgba(255,77,109,.5); background:rgba(255,77,109,.07) }
  @media (max-width:900px) { .slide { grid-template-columns:1fr; gap:1rem } .vis { height:34vh } }
</style>
</head>
<body>
<header>
  <svg class="gauge" viewBox="0 0 256 256"><defs><linearGradient id="a" x1="40" y1="200" x2="216" y2="200" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#00f0ff"/><stop offset="1" stop-color="#ff2bd6"/></linearGradient></defs>
    <rect x="8" y="8" width="240" height="240" rx="56" fill="#0c0c1a"/><path d="M 70.6 185.4 A 81 81 0 1 1 185.4 185.4" fill="none" stroke="url(#a)" stroke-width="14" stroke-linecap="round"/>
    <line x1="128" y1="128" x2="170" y2="80" stroke="#fff" stroke-width="10" stroke-linecap="round"/><circle cx="128" cy="128" r="14" fill="#06060c" stroke="#00f0ff" stroke-width="6"/></svg>
  <h1>OPEN <b>CRUISE</b> CONTROL</h1><span class="sp"></span><span class="v" id="where"></span>
</header>

<div id="stage">
  <section class="slide on">
    <div><div class="k">01 &#xB7; ASK</div><h2>One box.<br>Say what you want.</h2>
      <p>Type it the way you'd say it. It works it out step by step on this PC: commands, programs, files, the screen.</p>
      <p>Every step shows live, with the reason for it. <b>You can correct it while it works.</b></p></div>
    <div class="vis"><div class="bar"><i></i><i></i><i></i><span>WHAT DO YOU WANT DONE?</span></div>
      <div class="askbox"><span class="typed">Find the 20 biggest files on C:</span></div>
      <div class="logl" style="animation-delay:3.4s"><span class="t">09:41:02</span><span class="d">think</span>  a quick listing does this, no screen needed</div>
      <div class="logl" style="animation-delay:4.2s"><span class="t">09:41:03</span><span class="c">do</span>    run: Get-ChildItem C:\ -Recurse -File | Sort Length&#x2026;</div>
      <div class="logl" style="animation-delay:5.4s"><span class="t">09:41:19</span><span class="g">ok</span>    finished (exit 0)</div>
      <div class="logl" style="animation-delay:6.0s"><span class="t">09:41:20</span><span class="g">done</span>  pagefile.sys 16 GB, trip.mp4 9.2 GB, &#x2026;</div></div>
  </section>

  <section class="slide">
    <div><div class="k">02 &#xB7; SHOW IT ONCE</div><h2>Record a task.<br>Replay it forever.</h2>
      <p>Press <b>Record</b> and do it the way you always do. It notes each click and shortcut, and what each box holds when you leave it. Never your keystrokes; password boxes are skipped.</p>
      <p>Pauses are learned too: a <b>To</b> box that takes two seconds to show up becomes "wait for it", not a fixed delay.</p></div>
    <div class="vis"><div class="bar"><i></i><i></i><i></i><span>Untitled - Message</span></div><span class="rec">REC</span>
      <div class="win"><span class="btn">New Email</span><span class="wait">waiting for the To box&#x2026;</span>
        <div class="fld to" data-l="To">lisa@acme.example</div><div class="fld subj" data-l="Subj">Weekly quote</div><span class="btn send">Send</span></div>
      <svg class="cursor" viewBox="0 0 24 24"><path d="M3 2l7 19 2.5-7.5L20 11z" fill="#fff" stroke="#000" stroke-width="1"/></svg>
      <div class="steps"><div style="animation-delay:.8s">1 click New Email</div><div style="animation-delay:2.4s">2 <span class="y">waited 2 s</span> for To</div>
        <div style="animation-delay:3.4s">3 type "lisa@acme&#x2026;"</div><div style="animation-delay:4.4s">4 type "Weekly quote"</div><div style="animation-delay:5.6s">5 click Send</div></div></div>
  </section>

  <section class="slide">
    <div><div class="k">03 &#xB7; IT FINDS THINGS</div><h2>Boxes move.<br>It still finds them.</h2>
      <p>Each step remembers several ways to find its target, and tries them in order: its id, its name, a near match, <b>the label next to it</b>, the text on screen, its picture, its place in the window.</p>
      <p>When a later way works, the step is <b>updated</b>, so the next run starts from the fix.</p></div>
    <div class="vis"><div class="bar"><i></i><i></i><i></i><span>finding: the box next to "To"</span></div>
      <div class="chain"><div>1 &#xB7; automation id</div><div>2 &#xB7; name + type</div><div>3 &#xB7; name, loosely</div><div class="win2">4 &#xB7; next to its label "To"</div><div>5 &#xB7; text &#xB7; picture &#xB7; place</div></div>
      <div class="moving"><span class="lbl">To</span><span class="box"></span></div></div>
  </section>

  <section class="slide">
    <div><div class="k">04 &#xB7; ONLY WHEN NEEDED</div><h2>Exact when it can.<br>Smart when it must.</h2>
      <p>A recorded task replays exactly, fast, with no model at all. Only if a step goes differently does the agent step in, <b>from that step</b>, with your description, your caveats and the screen in front of it.</p>
      <p>Nobody there? Then it stops at that step and tells you, instead of guessing.</p></div>
    <div class="vis"><div class="bar"><i></i><i></i><i></i><span>Send the weekly quote &#xB7; replay</span></div>
      <div class="tl"><div class="row ok" style="animation-delay:.3s"><span class="dot"></span>1 open Outlook</div>
        <div class="row ok" style="animation-delay:.9s"><span class="dot"></span>2 click New Email</div>
        <div class="row amb" style="animation-delay:1.6s"><span class="dot"></span>3 the To box isn't where it was</div>
        <div class="row ag" style="animation-delay:2.4s"><span class="dot"></span><span class="m">agent: looks, finds it under "Recipients", types the address</span></div>
        <div class="row ag" style="animation-delay:3.4s"><span class="dot"></span><span class="m">agent: types the subject, as recorded</span></div>
        <div class="row ag" style="animation-delay:4.0s"><span class="dot"></span><span class="m">agent: clicks Send</span> <span class="d">(you said yes)</span></div></div></div>
  </section>

  <section class="slide">
    <div><div class="k">05 &#xB7; YOU'RE IN CHARGE</div><h2>Nothing that can't<br>be undone, unasked.</h2>
      <p>Delete, send, install, accounts, security settings: those wait for your <b>yes</b>. It never types a password for you. Press <b>Esc</b>, push the mouse into the top-left corner, or hit Stop, and it stops.</p></div>
    <div class="vis"><div class="bar"><i></i><i></i><i></i><span>the run</span></div>
      <div class="okcard"><h3>OK TO DO THIS?</h3><div>click Button "Send"</div><div class="mono d" style="font-size:.8rem;margin-top:4px">Why it asks: "Send" looks like it sends something</div>
        <span class="pill go">YES, DO IT</span><span class="pill">NO</span><span class="pill">ALWAYS, IN THIS RUN</span></div>
      <div class="keys"><span>Esc = stop</span><span>mouse to top-left = stop</span><span>passwords: you type them</span><span>every step logged</span></div></div>
  </section>

  <section class="slide">
    <div><div class="k">06 &#xB7; PRIVATE</div><h2>It all stays<br>on this PC.</h2>
      <p>The models run here. The window it opens only answers this computer, with a one-time key. Nothing listens on the network, nothing needs an administrator, and nothing is installed in Windows.</p>
      <p>Seeing and clicking use what Windows already has: <b>no extra screen software at all.</b></p></div>
    <div class="vis"><div class="ring"></div><div class="pc">THIS PC</div>
      <span class="orb" style="left:12%;top:20%">models</span><span class="orb" style="left:70%;top:24%">your tasks</span>
      <span class="orb" style="left:14%;top:78%">logs</span><span class="orb" style="left:72%;top:80%">screenshots</span><span class="net">open to the network</span></div>
  </section>

  <section class="slide">
    <div><div class="k">07 &#xB7; TRUST, EARNED</div><h2>Watched, then previewed,<br>then on its own.</h2>
      <p>A new task shows you every run. Clean runs earn trust; any problem puts it back to watching. Trusted tasks can run on a <b>schedule</b>, or from your phone in <b>away mode</b>.</p></div>
    <div class="vis"><div class="ladder">
      <div class="rung"><span class="badge b1">NEW</span> asks first; you watch it run</div>
      <div class="rung"><span class="badge b2">PREVIEW</span> 3 clean runs: one OK and it goes</div>
      <div class="rung"><span class="badge b3">TRUSTED</span> 8 clean runs: on a schedule, or from your phone</div></div></div>
  </section>

  <section class="slide">
    <div><div class="k">08 &#xB7; ANY SCREEN</div><h2>Citrix. Remote desktops.<br>Old apps.</h2>
      <p>Where a window is only a picture, it reads the text off the screen with Windows' own text recognition, and clicks the words like buttons.</p></div>
    <div class="vis"><div class="bar"><i></i><i></i><i></i><span>Citrix Workspace &#xB7; remote app</span></div>
      <div class="pix"><div class="scan"></div><span class="w" style="left:8%;top:14%">Patient Lookup</span><span class="w" style="left:8%;top:38%">Account #</span>
        <span class="w" style="left:52%;top:38%">Search</span><span class="w" style="left:8%;top:62%">Print statement</span></div></div>
  </section>

  <button class="nav prev" id="prev" aria-label="previous">&#8249;</button><button class="nav next" id="next" aria-label="next">&#8250;</button>
  <div class="dots" id="dots"></div>
</div>

<footer>
  <div class="ptop"><div class="what" id="what">Starting&#x2026;</div><div class="pct" id="pct">0%</div></div>
  <div class="track"><div class="fill busy" id="fill"></div></div>
  <div class="sub" id="subw"><i id="sub"></i></div>
  <div class="chips" id="chips"></div>
  <div class="detail" id="detail"></div>
  <div class="final" id="final"></div>
</footer>

<script>
// ---- slides: auto-advance, pause while the mouse is over them, arrows and dots ----
const slides = [...document.querySelectorAll('.slide')];
let cur = 0, hold = false;
const dots = document.getElementById('dots');
slides.forEach((_, i) => { const b = document.createElement('button'); b.onclick = () => go(i); dots.appendChild(b); });
function go(i) {
  slides[cur].classList.remove('on'); cur = (i + slides.length) % slides.length;
  const s = slides[cur]; s.classList.remove('on'); void s.offsetWidth;                    // restart its animations
  s.querySelectorAll('*').forEach(e => { e.style.animationName = 'none'; void e.offsetWidth; e.style.animationName = ''; });
  s.classList.add('on');
  [...dots.children].forEach((d, k) => d.classList.toggle('on', k === cur));
}
document.getElementById('prev').onclick = () => go(cur - 1);
document.getElementById('next').onclick = () => go(cur + 1);
document.addEventListener('keydown', e => { if (e.key === 'ArrowRight') go(cur + 1); if (e.key === 'ArrowLeft') go(cur - 1); });
document.getElementById('stage').addEventListener('mouseenter', () => hold = true);
document.getElementById('stage').addEventListener('mouseleave', () => hold = false);
go(0);
setInterval(() => { if (!hold) go(cur + 1); }, 9000);

// ---- progress: the installer rewrites progress.js next to this page; it is read again every second ----
// (a plain <script> include works from a file on disk, where reading files any other way is blocked)
const WEIGHT = { check: 2, kit: 8, programs: 18, python: 8, models: 58, icons: 6 };
function render(p) {
  if (!p) return;
  const st = p.stages || [];
  let total = 0, done = 0;
  for (const s of st) {
    const w = WEIGHT[s.id] || 5; total += w;
    if (['ok', 'bad', 'skip'].includes(s.state)) done += w;
    else if (s.state === 'run') done += w * (typeof s.pct === 'number' ? s.pct / 100 : 0.1);
  }
  const pct = p.finished ? 100 : Math.min(99, Math.round(100 * done / (total || 1)));
  document.getElementById('pct').textContent = pct + '%';
  const fill = document.getElementById('fill');
  fill.style.width = pct + '%'; fill.classList.toggle('busy', !p.finished);
  const run = st.find(s => s.state === 'run');
  document.getElementById('what').textContent = p.finished ? (p.failed ? 'Finished, with something to look at' : 'All set') : (run ? run.title : 'Working\u2026');
  const sub = document.getElementById('sub'), subw = document.getElementById('subw');
  subw.style.visibility = run && typeof run.pct === 'number' ? 'visible' : 'hidden';
  if (run && typeof run.pct === 'number') sub.style.width = run.pct + '%';
  document.getElementById('detail').textContent = p.finished ? '' : (p.detail || '');
  document.getElementById('chips').innerHTML = st.map(s => `<span class="chip ${s.state || ''}" title="${(s.result || '').replace(/"/g, '&quot;')}">${s.title}</span>`).join('');
  document.getElementById('where').textContent = p.dir ? 'installing to ' + p.dir : '';
  const f = document.getElementById('final');
  if (p.finished) {
    f.style.display = 'block'; f.classList.toggle('bad', !!p.failed);
    f.innerHTML = p.failed ? `<b>${p.failed}</b> Run the installer again to retry those; everything that finished is kept. The window behind this one has the details.`
                           : '<b>Open Cruise Control is opening.</b> Its setup page takes it from here. You can close this tab.';
  }
  document.title = (p.finished ? '\u2713 ' : pct + '% \u00B7 ') + 'Installing Open Cruise Control';
}
let last = 0;
function poll() {
  const s = document.createElement('script');
  s.src = 'progress.js?' + Date.now();
  s.onload = () => { s.remove(); if (window.OCCP && window.OCCP.t !== last) { last = window.OCCP.t; render(window.OCCP); } if (!(window.OCCP && window.OCCP.finished)) setTimeout(poll, 1000); };
  s.onerror = () => { s.remove(); setTimeout(poll, 1500); };              // half-written, or not there yet: try again
  document.head.appendChild(s);
}
poll();
</script>
</body>
</html>
'@
}

# Files you edit or the kit writes: an update never overwrites them.
$Keep = 'settings.json', 'models.json', 'watch.json', 'notify.urls', 'policy.json', 'printer.json', 'sites.txt', 'deal-sources.json'

# ---- 1. Can this PC run it? (before anything is downloaded) -------------------------------------------
Step 'Checking this PC'
if (-not $IsWin -and -not $env:OCC_INSTALL_TEST) { Stop-Install 'This installer is for Windows. On a Mac or Linux, unpack the kit and run: pwsh setup-platform.ps1 -OpenAdapt' }
if ($IsWin) {
    $gpo = @('MachinePolicy', 'UserPolicy' | ForEach-Object { Get-ExecutionPolicy -Scope $_ }) | Where-Object { $_ -in 'AllSigned', 'Restricted' }
    if ($gpo) {
        Stop-Install ("The organization's policy only lets PowerShell run $(if ($gpo -contains 'Restricted') { 'no scripts' } else { 'signed scripts' }) " +
                      "('$($gpo[0])', set by Group Policy, which a user can't change). The kit is PowerShell scripts, so it can't run here " +
                      "until IT allows it or the kit is signed with a certificate this PC trusts (tools\sign-kit.ps1).")
    }
    try { Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force } catch { }   # this window only; nothing is saved
    # Smart App Control on (enforcement) will block the kit's unsigned scripts at runtime. We can read it but never
    # change it (that needs an administrator and a Windows reset to undo). Warn now; don't stop, in case it's being
    # installed to sign later or to a folder the person will exempt.
    $sac = try { (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -ErrorAction Stop).VerifiedAndReputablePolicyState } catch { $null }
    if ($sac -eq 1) {
        Say ('   Smart App Control is ON on this PC. It will block this unsigned kit''s scripts and screen control. ' +
             'To use it here, turn Smart App Control off in Windows Security > App & browser control (needs an ' +
             'administrator; a Windows reset to turn back on), or install a signed build.') 'Yellow'
    }
}
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
# Work proxies: use the PC's proxy with your Windows sign-in, and tell pip and Ollama about it too.
try {
    $wp = [Net.WebRequest]::GetSystemWebProxy(); $wp.Credentials = [Net.CredentialCache]::DefaultNetworkCredentials
    [Net.WebRequest]::DefaultWebProxy = $wp
    $probe = [Uri]'https://pypi.org/'; $px = $wp.GetProxy($probe)
    if ($px -and $px.AbsoluteUri -ne $probe.AbsoluteUri -and -not $env:HTTPS_PROXY) {
        $env:HTTPS_PROXY = $px.AbsoluteUri; $env:HTTP_PROXY = $px.AbsoluteUri
        Say "   using this PC's proxy: $($px.Authority)"
    }
} catch { }

# The install folder: an existing kit on this PC first (so an update lands where you already use it), unless -Dir.
function Find-ExistingKits([string]$Default) {
    $found = New-Object System.Collections.Generic.List[string]
    $add = {
        param([string]$d)
        if (-not $d) { return }
        try { $d = [IO.Path]::GetFullPath($d).TrimEnd('\', '/') } catch { return }
        if ((Test-Path (Join-Path $d 'openadapt/frontdoor.ps1')) -and -not ($found -contains $d)) { $found.Add($d) }
    }
    if ($IsWin) {                                  # 1. where the Open Cruise Control icons point
        try {
            $sh = New-Object -ComObject WScript.Shell
            foreach ($p in [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs')) {
                $l = Join-Path $p 'Open Cruise Control.lnk'
                if ($p -and (Test-Path $l)) { & $add (Split-Path $sh.CreateShortcut($l).TargetPath) }
            }
        } catch { }
        # 2. <drive>:\OCC and the like on local drives (not network drives: a disconnected one can hang)
        foreach ($dr in [IO.DriveInfo]::GetDrives()) {
            if ($dr.DriveType -notin 'Fixed', 'Removable') { continue }
            try { if (-not $dr.IsReady) { continue } } catch { continue }
            foreach ($n in 'OCC', 'fieldkit', 'Open Cruise Control', 'OpenCruiseControl') { & $add (Join-Path $dr.RootDirectory.FullName $n) }
        }
    }
    & $add $Default                                # 3. the default place, last
    , $found.ToArray()
}
if (-not $PSBoundParameters.ContainsKey('Dir')) {
    $kits = @(Find-ExistingKits $Dir)
    if ($kits.Count -eq 1) { $Dir = $kits[0]; Say "   found the kit already on this PC: $Dir (updating it there; -Dir <folder> puts it somewhere else)" }
    elseif ($kits.Count -gt 1) {
        Say '   Open Cruise Control is already on this PC in more than one place:'
        for ($i = 0; $i -lt $kits.Count; $i++) { Say ("     {0}. {1}{2}" -f ($i + 1), $kits[$i], $(if ($i -eq 0) { '   <- the one your icon opens, if you have one' })) }
        $pick = 1
        if (-not [Console]::IsInputRedirected) {
            $a = Read-Host "   Which one should it update? (1-$($kits.Count), Enter = 1)"
            if ($a -match '^\d+$' -and [int]$a -ge 1 -and [int]$a -le $kits.Count) { $pick = [int]$a }
        }
        $Dir = $kits[$pick - 1]; Say "   updating: $Dir"
    }
}
# Refuse anything that could spray files somewhere they don't belong.
$Dir = [IO.Path]::GetFullPath($Dir)
$dirRoot = [IO.Path]::GetPathRoot($Dir)
$guard = @($dirRoot, $HOME, $env:USERPROFILE, $env:LOCALAPPDATA, $env:APPDATA, $env:WINDIR, $env:ProgramFiles, ${env:ProgramFiles(x86)}) |
         Where-Object { $_ } | ForEach-Object { [IO.Path]::GetFullPath($_).TrimEnd('\', '/') }
if ($guard -contains $Dir.TrimEnd('\', '/')) { Stop-Install "-Dir $Dir is a whole drive or system folder. Give a folder of its own, like $(Join-Path $Dir 'OCC')." }
$hasKit = Test-Path (Join-Path $Dir 'openadapt/frontdoor.ps1')
if ((Test-Path $Dir) -and -not $hasKit -and @(Get-ChildItem $Dir -Force -ErrorAction SilentlyContinue).Count) {
    Stop-Install "$Dir already has other files in it and isn't a kit. Choose an empty or new folder with -Dir."
}
if (-not (Test-Path $Dir)) { $script:MadeDir = $Dir }
try {
    New-Item -ItemType Directory -Force $Dir | Out-Null
    $t = Join-Path $Dir ".write-test-$PID"; [IO.File]::WriteAllText($t, 'x'); Remove-Item $t -Force
} catch { Stop-Install "Can't write to $Dir ($($_.Exception.Message)). Choose another folder with -Dir." }
$freeGB = [math]::Floor(([IO.DriveInfo]$dirRoot).AvailableFreeSpace / 1GB)
Say "   install folder: $Dir  ($freeGB GB free on $dirRoot)"
Say "   PowerShell $($PSVersionTable.PSVersion), running as $([Environment]::UserName) (no administrator needed)"
if ($freeGB -lt 4 -and -not $CheckOnly) { Stop-Install "Only $freeGB GB free on $dirRoot. The programs need about 3 GB, plus 1-20 GB for models." }
if ($CheckOnly) {
    if ($script:MadeDir) { Remove-Item $script:MadeDir -Force -ErrorAction SilentlyContinue }
    Say "`nThis PC can run the installer. Run it again without -CheckOnly to install." 'Green'; exit 0
}
# The log stays in the temp folder until the kit is in place, so a stopped run leaves nothing in the install folder.
try { Start-Transcript -Path $script:TmpLog -Append | Out-Null } catch { }
Start-Show
Set-Show check ok
Set-Show kit run -Detail 'getting the kit'

# ---- 2. The kit itself -----------------------------------------------------------------------------------
# Share links point at a web page; these are the forms that download the file itself.
function ConvertTo-DownloadLink([string]$u) {
    if ($u -match 'drive\.google\.com/(?:file/d/|open\?id=|uc\?(?:.*&)?id=)([\w-]{20,})') {
        return "https://drive.usercontent.google.com/download?id=$($Matches[1])&export=download&confirm=t"
    }
    if ($u -match '(^https?://[^/]*dropbox\.com/)') { if ($u -match '[?&]dl=0') { return ($u -replace '([?&])dl=0', '${1}dl=1') }; if ($u -notmatch '[?&]dl=1') { return $u + $(if ($u -match '\?') { '&' } else { '?' }) + 'dl=1' } }
    if ($u -match '^https?://([^/]*\.sharepoint\.com|1drv\.ms|onedrive\.live\.com)/' -and $u -notmatch '[?&]download=1') {
        return $u + $(if ($u -match '\?') { '&' } else { '?' }) + 'download=1'
    }
    $u
}
# The kit's top folder inside a zip or folder: the one holding openadapt\ (a full kit or a patch).
function Find-KitIn([string]$folder) {
    if (Test-Path (Join-Path $folder 'openadapt') -PathType Container) { return (Get-Item $folder).FullName }
    Get-ChildItem $folder -Directory -Recurse -Depth 2 -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName 'openadapt') -PathType Container } | Select-Object -First 1 -ExpandProperty FullName
}
# A patch zip carries only the files that changed, so it can update a kit but not start one.
$Core = 'Open-Cruise-Control.bat', 'setup-platform.ps1', 'assets/occ.ico', 'openadapt/frontdoor.ps1', 'openadapt/platform.ps1',
        'openadapt/llm.ps1', 'openadapt/planner.ps1', 'openadapt/trust.ps1', 'openadapt/setup-openadapt.ps1'
function Test-FullKit([string]$folder) { -not @($Core | Where-Object { -not (Test-Path (Join-Path $folder $_)) }) }
function Get-DownloadsDir {
    try {   # Downloads can be moved (OneDrive, another drive); Explorer keeps the real place here
        $v = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -ErrorAction Stop).'{374DE290-123F-4565-9164-39C4925E467B}'
        if ($v) { $v = [Environment]::ExpandEnvironmentVariables($v); if (Test-Path $v) { return $v } }
    } catch { }
    Join-Path $HOME 'Downloads'
}

Step 'Getting the kit'
$tmpDir = Join-Path ([IO.Path]::GetTempPath()) "occ-install-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
$src = $null; $zip = $null; $srcName = ''
if ($From) {
    if (Test-Path $From -PathType Leaf) { $zip = (Get-Item $From).FullName; $srcName = $zip }
    elseif (Test-Path $From -PathType Container) { $src = Find-KitIn $From; $srcName = $From; if (-not $src) { Stop-Install "$From doesn't contain the kit (no openadapt\frontdoor.ps1)." } }
    elseif ($From -match '^https?://') {
        New-Item -ItemType Directory -Force $tmpDir | Out-Null
        $zip = Join-Path $tmpDir 'kit.zip'; $link = ConvertTo-DownloadLink $From; $srcName = $From
        Say "   downloading $link"
        try { Invoke-WebRequest $link -OutFile $zip -UseBasicParsing } catch { Stop-Install "Couldn't download the kit: $($_.Exception.Message)" }
    }
    else { Stop-Install "-From $From is neither a file, a folder nor a web link." }
} elseif ($PSScriptRoot -and (Test-Path (Join-Path $PSScriptRoot 'openadapt') -PathType Container) -and
          [IO.Path]::GetFullPath($PSScriptRoot).TrimEnd('\', '/') -ne $Dir.TrimEnd('\', '/')) {
    $src = $PSScriptRoot; $srcName = $PSScriptRoot           # run from an unpacked kit somewhere else
} else {
    $dl = Get-DownloadsDir
    $zip = Get-ChildItem $dl -Filter 'open-cruise-control*.zip' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending |
           Select-Object -First 1 -ExpandProperty FullName
    if (-not $zip) {
        if ($hasKit) { $src = $Dir; $srcName = "$Dir (already installed; finishing setup)" }
        else { Stop-Install "No kit found. Put open-cruise-control-...zip in $dl, or run with -From <link to the zip>." }
    } else { $srcName = $zip }
}
if ($Sha256 -and -not $zip) { Stop-Install "-Sha256 checks a zip, but the kit is coming from the folder $srcName. Give the zip with -From, or leave -Sha256 out." }
if ($zip) {
    $head = New-Object byte[] 2
    $fs = [IO.File]::OpenRead($zip); try { $null = $fs.Read($head, 0, 2) } finally { $fs.Close() }
    if ([Text.Encoding]::ASCII.GetString($head) -ne 'PK') {
        Stop-Install "What came back from $srcName isn't a zip (probably a sign-in or preview page). Download the zip in the browser, then run this again."
    }
    $got = (Get-FileHash $zip -Algorithm SHA256).Hash
    if ($Sha256 -and $got -ne $Sha256.Trim().ToUpper()) { Stop-Install "The zip's SHA-256 is $got, not the $Sha256 you gave. Not using it." }
    Say "   $srcName"
    Say "   SHA-256 $got$(if ($Sha256) { ' (matches)' })"
    $unz = Join-Path $tmpDir 'kit'
    New-Item -ItemType Directory -Force $unz | Out-Null
    Set-Show kit run -Detail "unpacking $(Split-Path $zip -Leaf)"
    Expand-Archive $zip -DestinationPath $unz -Force
    $src = Find-KitIn $unz
    if (-not $src) { Stop-Install "$srcName isn't an Open Cruise Control zip (there's no openadapt folder in it)." }
}
if (-not $hasKit -and -not (Test-FullKit $src)) {
    Stop-Install "$srcName is a patch (only changed files), and there's no kit in $Dir to patch yet. Use the full kit zip first."
}

$same = ([IO.Path]::GetFullPath($src).TrimEnd('\', '/')) -eq $Dir.TrimEnd('\', '/')
if ($same) { Done 'kit' "in place at $Dir" }
else {
    $new = 0; $upd = 0; $kept = 0
    # Only the kit's own files. A kit folder in use also holds programs, models, Python and logs (many GB): those are
    # never copied from one kit to another; this PC downloads its own in the steps below.
    $skip = '^(models|bin|_archive|logs|browsers)([\\/]|$)|^openadapt[\\/](python|logs|browsers|home|_setup)([\\/]|$)|[\\/]__pycache__[\\/]|' +
            '^tools[\\/](changedetection[\\/]site-packages|cad[\\/](env|python))([\\/]|$)'
    $files = @(Get-ChildItem $src -Recurse -File -Force | Where-Object { $_.FullName.Substring($src.Length).TrimStart('\', '/') -notmatch $skip })
    $k = 0
    foreach ($f in $files) {
        $k++
        if ($k % 25 -eq 0) { Set-Show kit run -Pct ([math]::Floor(100 * $k / $files.Count)) -Detail "copying the kit: $k of $($files.Count) files" }
        $rel = $f.FullName.Substring($src.Length).TrimStart('\', '/')
        $to = Join-Path $Dir $rel
        if (Test-Path $to) {
            if ($Keep -contains $f.Name) { $kept++; continue }
            $upd++
        } else { $new++ }
        New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null
        Copy-Item $f.FullName $to -Force
    }
    Done 'kit' "$(if ($hasKit) { "updated: $upd replaced, $new new, $kept of your settings files kept" } else { "installed: $new files" })"
}
# Files a newer version no longer has (removed-files.txt, one path per line, relative to the kit): only inside the kit.
$rmList = Join-Path $Dir 'removed-files.txt'
if ($hasKit -and (Test-Path $rmList)) {
    $gone = 0; $root = $Dir.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    foreach ($line in Get-Content $rmList) {
        $rel = $line.Trim(); if (-not $rel -or $rel.StartsWith('#') -or $rel -match '\.\.') { continue }
        $full = [IO.Path]::GetFullPath((Join-Path $Dir $rel))
        if (-not $full.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) -or $full.TrimEnd('\', '/') -eq $Dir.TrimEnd('\', '/')) { continue }
        if (Test-Path -LiteralPath $full) { Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction SilentlyContinue; $gone++ }
    }
    if ($gone) { Done 'old files' "removed $gone that this version no longer uses" }
}
Set-Show kit ok -Detail ''
if (Test-Path $tmpDir) { Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
. (Join-Path $Dir 'openadapt/platform.ps1')
Unblock-KitFiles $Dir                                     # downloaded files carry Windows' "from the internet" mark
New-Item -ItemType Directory -Force (Join-Path $Dir 'models/ollama') | Out-Null    # the front door points Ollama here
# Models already in the kit folder this ran from (an unpacked kit that was used before, or a USB stick): brought over
# instead of downloaded again. Moved on the same drive, copied from another (platform.ps1 Move-KitModels).
if (-not $same -and $src -and (Test-Path -LiteralPath (Join-Path $src 'models/ollama/manifests'))) {
    Set-Show kit run -Detail 'bringing over the models already in that folder'
    $mv = try { Move-KitModels (Join-Path $src 'models/ollama') (Join-Path $Dir 'models/ollama') } catch { [pscustomobject]@{ How = ''; Skipped = $_.Exception.Message } }
    if ($mv.How) { Done 'models found' "$($mv.How) $($mv.Files) files ($($mv.GB) GB) from $src, so they aren't downloaded again" }
    elseif ($mv.Skipped) { Done 'models found' "not brought over from ${src}: $($mv.Skipped)" }
    Set-Show kit ok -Detail ''
}

# Open Cruise Control's page now, not after the downloads: you can connect Telegram (and look around) while Ollama,
# Python and the models come down. It reads this script's progress and leaves those to it until it is done.
$script:EarlyDoor = $false
New-Item -ItemType Directory -Force (Join-Path $Dir 'openadapt/logs') | Out-Null
$script:InstallState = Join-Path $Dir 'openadapt/logs/installing.json'
Write-Show
if (-not $NoStart -and $IsWin) {
    if (Test-DoorOpen) { $script:EarlyDoor = $true; Say '   Open Cruise Control is already open: it shows this install as it goes.' }
    else {
        try {
            Start-Process (Join-Path $Dir 'Open-Cruise-Control.bat') -WorkingDirectory $Dir -WindowStyle Minimized
            $script:EarlyDoor = $true
            Say '   Opened Open Cruise Control: connect Telegram there while the rest downloads.' 'Green'
        } catch { Say "   (couldn't open Open Cruise Control yet: $($_.Exception.Message); it opens when this finishes)" 'Yellow' }
    }
}

# A program the organization blocks from running out of your profile (AppLocker, Smart App Control) shows up here,
# not at download time.
function Test-Runs([string]$exe, [string]$arg) {
    $ErrorActionPreference = 'Continue'         # a warning on stderr (Ollama's "no server yet") is not a failure
    try { $out = & $exe $arg 2>&1 | Out-String; if ($LASTEXITCODE -ne 0) { return "exit $LASTEXITCODE $($out.Trim())" }; return '' }
    catch { return $_.Exception.Message }
}
function Get-BlockedNote([string]$msg) {
    if ($msg -match '(?i)group policy|administrator has blocked|application control|smart app control|not allowed|0x800711C7|4551') {
        return "BLOCKED by this PC's policy ($msg). Only IT can allow programs to run from $Dir; see IT-ADMIN.txt."
    }
    "FAILED: $msg"
}

# ---- 3. Programs ---------------------------------------------------------------------------------------
$ollama = $null
if ($NoPrograms) { Done 'programs' 'skipped (-NoPrograms)' }
else {
    Step 'Programs: Ollama and Node.js (checked against their published SHA-256)'
    Set-Show programs run -Detail 'downloading Ollama and Node.js, checked against their published SHA-256'
    try { & (Join-Path $Dir 'setup-platform.ps1') -Only ollama, node } catch { Say "   $($_.Exception.Message)" 'Red' }
    $ollama = Find-KitExe 'ollama'
    if (-not $ollama) { Done 'ollama' 'FAILED: not downloaded (see the lines above)' }
    else {
        $err = Test-Runs $ollama '--version'
        Done 'ollama' $(if ($err) { Get-BlockedNote $err } else { "ok ($ollama)" })
        if ($err) { $ollama = $null }
    }
    Set-Show programs $(if ($ollama) { 'ok' } else { 'bad' })
}
if ($NoPrograms) { Set-Show programs skip }

# ---- 4. Python (the agent, notices and add-ons run on it) ----------------------------------------------
if ($NoEngine) { Done 'python' 'skipped (-NoEngine)'; Set-Show python skip }
else {
    Step 'Python 3.12 (embeddable, inside the kit folder)'
    Set-Show python run -Detail 'Python 3.12, inside the kit folder'
    # Up to v7.0 this Python also carried the browser teaching engine and Windows-MCP (about 650 MB). They're gone:
    # rebuild it small, unless an add-on (part design) lives in it too; then only the old packages are taken out.
    $site = Join-Path $Dir 'openadapt/python/Lib/site-packages'
    $rebuild = $false
    $pyDir0 = Join-Path $Dir 'openadapt/python'
    $mbBefore = if (Test-Path $pyDir0) { [math]::Round((Get-ChildItem $pyDir0 -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum / 1MB) } else { 0 }
    $oldMB = 0
    if (Test-Path (Join-Path $site 'openadapt_flow')) {
        $oldMB = $mbBefore
        if (-not (Test-Path (Join-Path $site 'cadquery'))) { $rebuild = $true }
    }
    # Otherwise take out only what the old engines brought, and only what nothing still installed needs
    # (tools\prune-python.py): part design, the game demo and notices keep everything they use.
    $py0 = Join-Path $Dir 'openadapt/python/python.exe'
    $prune = Join-Path $Dir 'tools/prune-python.py'
    if (-not $rebuild -and (Test-Path $py0) -and (Test-Path $prune)) {
        $plan = & { $ErrorActionPreference = 'Continue'; & $py0 -X utf8 $prune --dry-run 2>$null } | Select-Object -Last 1
        $o = try { $plan | ConvertFrom-Json } catch { $null }
        if ($o -and @($o.remove).Count) {
            Say "   taking $(@($o.remove).Count) packages of the old engines out of the kit Python (about $($o.mb) MB; add-ons keep theirs)"
            & { $ErrorActionPreference = 'Continue'; & $py0 -X utf8 $prune 2>&1 | Out-Null }
            if ($oldMB -eq 0) { $oldMB = 1 }                       # report the size change below
        }
    }
    foreach ($old in 'openadapt/browsers', 'openadapt/home') {
        $p0 = Join-Path $Dir $old
        if (Test-Path $p0) {
            Remove-Item $p0 -Recurse -Force -ErrorAction SilentlyContinue
            if (Test-Path $p0) { Say "   couldn't remove $p0 (this Windows account isn't allowed into part of it). It's unused now; delete it as the account that made it, or leave it." 'Yellow' }
        }
    }
    try {
        if ($rebuild) { & (Join-Path $Dir 'openadapt/setup-openadapt.ps1') -Force } else { & (Join-Path $Dir 'openadapt/setup-openadapt.ps1') }
        $py = Get-KitPython
        $err = if ($py) { Test-Runs $py '--version' } else { 'Python is missing after setup' }
        $newMB = [math]::Round((Get-ChildItem (Join-Path $Dir 'openadapt/python') -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum / 1MB)
        Done 'python' $(if ($err) { Get-BlockedNote $err } elseif ($oldMB -and $mbBefore -gt $newMB) { "ok ($newMB MB; $($mbBefore - $newMB) MB of the old engine removed)" } else { 'ok' })
        Set-Show python $(if ($err) { 'bad' } else { 'ok' })
    } catch { Done 'python' (Get-BlockedNote $_.Exception.Message); Set-Show python bad }
}

# ---- 5. Models -----------------------------------------------------------------------------------------
# Through Ollama's own API on this PC, which reports how far each download is (for this window and the slideshow).
function Invoke-OllamaPull([string]$Model, [string]$Url, [int]$K, [int]$N) {
    try {
        $req = [Net.HttpWebRequest]::Create("$Url/api/pull")
        $req.Method = 'POST'; $req.ContentType = 'application/json'; $req.Proxy = $null          # 127.0.0.1: never through a proxy
        $req.Timeout = 60000; $req.ReadWriteTimeout = 15 * 60000
        $body = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -Compress @{ model = $Model; name = $Model; stream = $true }))
        $rs = $req.GetRequestStream(); $rs.Write($body, 0, $body.Length); $rs.Close()
        $rd = New-Object IO.StreamReader($req.GetResponse().GetResponseStream())
        $layers = @{}; $last = [datetime]::MinValue; $t0 = Get-Date; $status = ''
        while ($null -ne ($line = $rd.ReadLine())) {
            if (-not $line.Trim()) { continue }
            $o = $line | ConvertFrom-Json
            if ($o.error) { throw [string]$o.error }
            $status = [string]$o.status
            if ($o.digest -and $o.total) { $layers[[string]$o.digest] = @([double]$o.completed, [double]$o.total) }
            if (((Get-Date) - $last).TotalMilliseconds -lt 900) { continue }
            $last = Get-Date
            $done = ($layers.Values | ForEach-Object { $_[0] } | Measure-Object -Sum).Sum; $all = ($layers.Values | ForEach-Object { $_[1] } | Measure-Object -Sum).Sum
            if ($all -gt 0) {
                $pct = [math]::Floor(100 * $done / $all); $secs = ((Get-Date) - $t0).TotalSeconds
                $rate = if ($secs -gt 2) { $done / $secs } else { 0 }
                $eta = if ($rate -gt 0) { [math]::Ceiling(($all - $done) / $rate / 60) } else { $null }
                $txt = '{0}  {1:N1} of {2:N1} GB{3}{4}' -f $Model, ($done / 1GB), ($all / 1GB), $(if ($rate) { '  -  {0:N0} MB/s' -f ($rate / 1MB) }), $(if ($eta) { "  -  about $eta min left" })
                Set-Show models run -Pct $pct -Detail $txt
                [Console]::Write(("`r   {0,3}%  {1}      " -f $pct, $txt))        # console only: the log gets the result, not every repaint
            } elseif ($status) { Set-Show models run -Detail "$Model  ($status)" }
        }
        $rd.Close(); [Console]::WriteLine()
        if ($status -eq 'success') { 'ok' } else { "FAILED: the download ended with '$status'" }
    } catch { [Console]::WriteLine(); "FAILED: $($_.Exception.Message)" }
}
if ($NoModels) { Done 'models' 'skipped (-NoModels)'; Set-Show models skip }
elseif (-not $ollama -and -not (Find-KitExe 'ollama')) { Done 'models' 'skipped: no working Ollama'; Set-Show models bad }
else {
    if (-not $ollama) { $ollama = Find-KitExe 'ollama' }
    $vram = Get-VramGB; $ram = Get-RamGB
    if (-not $Models) {
        # Same fit rule as llm.ps1: on the graphics card if it fits, otherwise in RAM when there's no real graphics card.
        # The agent's model sees the screen (qwen3-vl); lfm3 + the embedding model route away-mode and scheduled requests.
        $Models = @('qwen3-embedding:0.6b', 'lfm3:1.7b')
        # The -instruct editions: the plain qwen3-vl tags think at length before every answer even when asked not to
        # (seen 2026-12-21: 160-483 s a step on a laptop's processor). Same size, same pictures, straight answers.
        $Models += if ($vram -ge 8) { 'qwen3-vl:8b-instruct' } elseif ($vram -ge 4 -or $ram -ge 12) { 'qwen3-vl:4b-instruct' } else { 'qwen3-vl:2b-instruct' }
        if ($vram -ge 11 -or ($vram -lt 2 -and $ram -ge 22)) { $Models += 'gemma4:12b' }   # 24 GB PCs report 22-23 (memory kept for graphics)
    }
    Step "Models for this PC ($vram GB graphics memory, $ram GB RAM): $($Models -join ', ')"
    $url = 'http://127.0.0.1:11434'
    $up = { try { Invoke-RestMethod "$url/api/tags" -TimeoutSec 3 | Out-Null; $true } catch { $false } }
    $started = $null
    if (& $up) { Say "   an Ollama is already running on this PC; models go wherever it keeps them" }
    else {
        $env:OLLAMA_HOST = '127.0.0.1:11434'                 # this computer only: nothing is opened to the network
        $env:OLLAMA_MODELS = Join-Path $Dir 'models/ollama'
        $sp = @{ FilePath = $ollama; ArgumentList = 'serve'; PassThru = $true }
        if ($IsWin) { $sp.WindowStyle = 'Hidden' }
        $started = Start-Process @sp
        for ($i = 0; $i -lt 60 -and -not (& $up); $i++) { Start-Sleep -Milliseconds 500 }
    }
    if (-not (& $up)) { Done 'models' "FAILED: Ollama didn't start"; Set-Show models bad }
    else {
        $env:OLLAMA_HOST = '127.0.0.1:11434'
        $sizeGB = @{ 'qwen3-embedding:0.6b' = 0.7; 'lfm3:1.7b' = 1.7; 'gemma4:e4b' = 9.5; 'gemma4:12b' = 8; 'qwen3-vl:8b' = 6.1; 'qwen3-vl:4b' = 3.3; 'qwen3-vl:2b' = 1.9; 'qwen3-vl:8b-instruct' = 6.2; 'qwen3-vl:4b-instruct' = 3.3; 'qwen3-vl:2b-instruct' = 1.9 }
        $k = 0
        foreach ($m in $Models) {
            $k++
            $need = if ($sizeGB[$m]) { $sizeGB[$m] } else { 0 }
            $free = ([IO.DriveInfo]$dirRoot).AvailableFreeSpace / 1GB
            if ($free - $need -lt 2) { Done "model $m" ("skipped: needs about $need GB, {0:N0} GB free" -f $free); continue }
            Set-Show models run -Pct 0 -Title "Models ($k of $($Models.Count))" -Detail "$m"
            Say "   $m"
            $r = Invoke-OllamaPull $m $url $k $Models.Count
            Done "model $m" $r
        }
        Set-Show models $(if (@($Steps | Where-Object { $_.Step -like 'model *' -and $_.Result -like 'FAILED*' }).Count) { 'bad' } else { 'ok' }) -Title 'Models' -Detail ''
    }
    if ($started) { Stop-Process -Id $started.Id -Force -ErrorAction SilentlyContinue }   # the front door starts it when needed
}

# ---- 6. Icons ------------------------------------------------------------------------------------------
Set-Show icons run -Detail 'desktop and Start menu icons'
if ($NoShortcut -or -not $IsWin) { Done 'icons' 'skipped'; Set-Show icons skip }
else {
    try {
        $sh = New-Object -ComObject WScript.Shell
        $places = @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs')) | Where-Object { $_ -and (Test-Path $_) }
        foreach ($p in $places) {
            $lnk = $sh.CreateShortcut((Join-Path $p 'Open Cruise Control.lnk'))
            $lnk.TargetPath = Join-Path $Dir 'Open-Cruise-Control.bat'
            $lnk.WorkingDirectory = $Dir
            $lnk.IconLocation = Join-Path $Dir 'assets\occ.ico'
            $lnk.WindowStyle = 7                               # minimized: no console flashing up
            $lnk.Description = 'Open Cruise Control'
            $lnk.Save()
        }
        Done 'icons' 'desktop and Start menu'; Set-Show icons ok
    } catch { Done 'icons' "FAILED: $($_.Exception.Message)"; Set-Show icons bad }
}

# ---- Mouse trails: ghost pointers in screenshots make screen reading misplace things. Off, and say so. -----------
$pc = Join-Path $Dir 'tools\pointer-check.ps1'
if ($IsWin -and (Test-Path $pc)) {
    try {
        $j = & powershell -NoProfile -ExecutionPolicy Bypass -File $pc -Fix -Json | Select-Object -Last 1 | ConvertFrom-Json
        if ($j.changed) { Done 'mouse trails' "were on; turned off (screenshots showed ghost pointers). tools\pointer-check.ps1 -Restore puts them back" }
        else { Done 'mouse trails' 'off (good for screen reading)' }
    } catch { Done 'mouse trails' "skipped (could not check: $($_.Exception.Message)); if they are on, turn them off in Mouse settings" }
}

# ---- Tray icon: starts at sign-in, shows what OCC is doing, opens the page or a terminal, says when Windows is about
# to restart and when OCC is back after one (tools\occ-tray.ps1; per user, a Startup shortcut, no admin). -NoShortcut skips it.
$tray = Join-Path $Dir 'tools\occ-tray.ps1'
if ($IsWin -and -not $NoShortcut -and (Test-Path $tray)) {
    try { & powershell -NoProfile -ExecutionPolicy Bypass -File $tray -Mode install | Out-Null; Done 'tray icon' 'in the notification area, and at every sign-in (tools\occ-tray.bat uninstall removes it)' }
    catch { Done 'tray icon' "skipped ($($_.Exception.Message)); tools\occ-tray.bat sets it up" }
}

# ---- Idle updates: a scheduled task (\OCC\, as you, no admin) that runs update.ps1 -Idle every hour, so the kit
# updates itself when nobody is using the PC and no task runs (asked 2026-12-27). It follows settings.json updates.auto
# and policy.json "updates": false (then there is none). OCC_NO_SCHEDULE=1 skips it (tests).
$updPs = Join-Path $Dir 'openadapt\update.ps1'
if ($IsWin -and $env:OCC_NO_SCHEDULE -ne '1' -and (Test-Path $updPs)) {
    try { $r = & powershell -NoProfile -ExecutionPolicy Bypass -File $updPs -Schedule 2>&1 | Select-Object -Last 1; Done 'idle updates' "$r (Task Scheduler > OCC; Settings > Updates turns it off)" }
    catch { Done 'idle updates' "skipped ($($_.Exception.Message)); the page still updates when it is open" }
}

# ---- Summary -------------------------------------------------------------------------------------------
Step 'Summary'
$Steps | ForEach-Object { Say ("   {0,-28} {1}" -f $_.Step, $_.Result) $(if ($_.Result -match '^(FAILED|BLOCKED)') { 'Red' } else { 'Gray' }) }
Say "`n   Installed in $Dir    log: $(Join-Path $Dir 'logs\install.log')"
Say '   To teach it something you do often: open it, press Record, do it once, press Stop, and say what it is for.'
try { Stop-Transcript | Out-Null } catch { }
try {
    New-Item -ItemType Directory -Force (Join-Path $Dir 'logs') | Out-Null
    Add-Content (Join-Path $Dir 'logs/install.log') (Get-Content $script:TmpLog -Raw); Remove-Item $script:TmpLog -Force
} catch { }
$bad = @($Steps | Where-Object { $_.Result -match '^(FAILED|BLOCKED)' })
$failedNote = if ($bad) { "$($bad.Count) step(s) didn't finish: $(($bad | ForEach-Object { $_.Step }) -join ', ')." } else { '' }
Write-Show -Finished -Failed $failedNote
if (-not $NoStart -and $IsWin) {
    if ($script:EarlyDoor -and (Test-DoorOpen)) { Say "`nDone. Open Cruise Control is already open: its setup page has the rest." 'Green' }
    else {
        Say "`nOpening Open Cruise Control: a bar at the top shows anything left to set up." 'Green'
        Start-Process (Join-Path $Dir 'Open-Cruise-Control.bat') -WorkingDirectory $Dir -WindowStyle Minimized
    }
}
# If Telegram (or another notice) was connected while this ran, say it's finished there too.
try {
    if (Test-Path (Join-Path $Dir 'openadapt/notify.urls')) {
        . (Join-Path $Dir 'openadapt/notify.ps1')
        $null = Send-Notice -Title 'Open Cruise Control is installed' -Body $(if ($bad) { "$failedNote Run the installer again to retry them." } else { 'Everything downloaded. It is ready on this PC.' })
    }
} catch { }
if ($bad) { Say "`n$($bad.Count) step(s) didn't finish; run this again to retry them (finished parts are skipped)." 'Yellow'; exit 2 }
exit 0
