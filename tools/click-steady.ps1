<#
  click-steady.ps1 - stop a worn mouse switch from breaking drags and double-clicking. No admin, no driver.
    click-steady.bat              set it up: run now and at every sign-in (Startup shortcut); turns Windows ClickLock
                                  off (it fights drags) and remembers the old setting
    click-steady-test.bat         20 s test: hold and drag, click; reports the switch's bounces (changes nothing)
    click-steady.bat run          just run now (tray icon: bounces caught, Pause, Exit)
    click-steady.bat uninstall    stop it, remove the shortcut, put ClickLock back as it was
  Options: -DelayMs 30 (how long a release is held back), -Buttons Left,Right

  How: a worn switch "bounces": while you hold it, the contact opens for a few milliseconds and closes again, and
  Windows sees release + press, so a drag drops or a click doubles. Like libinput's debouncing on Linux, every
  release is held back DelayMs; if the button closes again within that time, the release and the re-press are
  dropped (the button simply stays down). Otherwise the release is delivered, DelayMs late (unnoticeable).
  Built on a low-level mouse hook (SetWindowsHookEx WH_MOUSE_LL) and SendInput, compiled by PowerShell's Add-Type:
  no DLL on disk, Microsoft-signed parts only. Over windows of programs running as administrator it steps aside
  (Windows won't let it deliver the release there). Log: logs\click-steady.txt
  What it is NOT: it watches mouse buttons only (no keyboard hook, no key reading), sees no screen content, opens no
  network connection, and writes nothing but its own log. Its hidden window is just the tray icon's host.
#>
param(
    [ValidateSet('', 'run', 'install', 'uninstall', 'measure')][string]$Mode = '',
    [ValidateRange(5, 120)][int]$DelayMs = 30,
    [string[]]$Buttons = @('Left', 'Right'),
    [int]$Seconds = 20
)
$ErrorActionPreference = 'Stop'
$Kit = Split-Path $PSScriptRoot -Parent
$Logs = Join-Path $Kit 'logs'; New-Item -ItemType Directory -Force $Logs | Out-Null
$LogFile = Join-Path $Logs 'click-steady.txt'
$StateFile = Join-Path $Logs 'click-steady-state.json'
$Lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'Click Steady (OCC).lnk'
function Log([string]$m) { Add-Content $LogFile "$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))  $m"; Write-Host $m }

Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public static class ClickSteady {
    delegate IntPtr HookProc(int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr SetWindowsHookEx(int id, HookProc fn, IntPtr mod, uint tid);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
    [DllImport("kernel32.dll")] static extern IntPtr GetModuleHandle(string name);
    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] inputs, int size);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("advapi32.dll")] static extern bool OpenProcessToken(IntPtr p, uint access, out IntPtr tok);
    [DllImport("advapi32.dll")] static extern bool GetTokenInformation(IntPtr tok, int cls, out int info, int len, out int ret);
    [DllImport("user32.dll")] public static extern bool SystemParametersInfo(int a, int b, ref int c, int d);
    [DllImport("user32.dll")] public static extern bool SystemParametersInfo(int a, int b, IntPtr c, int d);

    [StructLayout(LayoutKind.Sequential)] struct POINT { public int x, y; }
    [StructLayout(LayoutKind.Sequential)] struct MSLL { public POINT pt; public uint data, flags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy; public uint data, flags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public MOUSEINPUT mi; }

    const int WM_LDOWN = 0x201, WM_LUP = 0x202, WM_RDOWN = 0x204, WM_RUP = 0x205, WM_MDOWN = 0x207, WM_MUP = 0x208;
    static readonly uint[] UpFlag = { 0x0004, 0x0010, 0x0040 };          // MOUSEEVENTF_LEFTUP, RIGHTUP, MIDDLEUP
    static IntPtr hook = IntPtr.Zero;
    static HookProc proc = Hook;                                          // kept alive: the GC must not collect it
    static Timer[] timers = new Timer[3];
    static bool[] pending = new bool[3], watch = new bool[3];
    static long[] pendAt = new long[3], lastUp = new long[3], lastDown = new long[3];
    static Stopwatch sw = Stopwatch.StartNew();
    public static int Delay = 30;
    public static bool Measure, Paused;
    public static int[] Caught = new int[3], Presses = new int[3], Skipped = new int[3];
    public static List<string> Events = new List<string>();               // measure mode: "button,kind,ms,gap"
    public static int MaxGap = 0;

    public static void Start(int delay, bool left, bool right, bool middle, bool measure) {
        Delay = delay; Measure = measure; watch[0] = left; watch[1] = right; watch[2] = middle;
        for (int i = 0; i < 3; i++) {
            int b = i; timers[i] = new Timer(); timers[i].Interval = Delay;
            timers[i].Tick += (s, e) => { timers[b].Stop(); if (pending[b]) { pending[b] = false; SendUp(b); } };
        }
        hook = SetWindowsHookEx(14, proc, GetModuleHandle(null), 0);      // WH_MOUSE_LL
        if (hook == IntPtr.Zero) throw new Exception("SetWindowsHookEx failed: " + Marshal.GetLastWin32Error());
    }
    public static void Stop() {
        for (int b = 0; b < 3; b++) if (pending[b]) { pending[b] = false; if (timers[b] != null) timers[b].Stop(); SendUp(b); }   // never leave a button stuck down
        if (hook != IntPtr.Zero) { UnhookWindowsHookEx(hook); hook = IntPtr.Zero; }
    }
    static void SendUp(int b) {
        var i = new INPUT[1]; i[0].type = 0; i[0].mi.flags = UpFlag[b];
        SendInput(1, i, Marshal.SizeOf(typeof(INPUT)));
    }
    static bool Elevated(POINT pt) {                                        // the window under the cursor runs as admin?
        uint pid; GetWindowThreadProcessId(WindowFromPoint(pt), out pid);
        if (pid == 0) return false;
        IntPtr p = OpenProcess(0x1000, false, pid);                         // PROCESS_QUERY_LIMITED_INFORMATION
        if (p == IntPtr.Zero) return true;                                  // can't even look: treat as protected
        try {
            IntPtr t; if (!OpenProcessToken(p, 0x0008, out t)) return true; // TOKEN_QUERY denied: elevated
            try { int e, r; return GetTokenInformation(t, 20, out e, 4, out r) && e != 0; } finally { CloseHandle(t); }   // TokenElevation
        } finally { CloseHandle(p); }
    }
    static IntPtr Hook(int code, IntPtr w, IntPtr l) {
        if (code >= 0) {
            int msg = w.ToInt32();
            int b = (msg == WM_LDOWN || msg == WM_LUP) ? 0 : (msg == WM_RDOWN || msg == WM_RUP) ? 1 : (msg == WM_MDOWN || msg == WM_MUP) ? 2 : -1;
            if (b >= 0 && watch[b]) {
                var m = (MSLL)Marshal.PtrToStructure(l, typeof(MSLL));
                bool injected = (m.flags & 1) != 0;                         // LLMHF_INJECTED: ours or another tool's
                bool down = msg == WM_LDOWN || msg == WM_RDOWN || msg == WM_MDOWN;
                long now = sw.ElapsedMilliseconds;
                if (!injected) {
                    if (Measure) {
                        long gap = down ? (lastUp[b] > 0 ? now - lastUp[b] : -1) : now - lastDown[b];
                        lock (Events) Events.Add(b + "," + (down ? "down" : "up") + "," + now + "," + gap);
                        if (down) { lastDown[b] = now; Presses[b]++; } else lastUp[b] = now;
                    } else if (!Paused) {
                        if (!down) {
                            if (Elevated(m.pt)) { Skipped[b]++; return CallNextHookEx(hook, code, w, l); }
                            pending[b] = true; pendAt[b] = now; timers[b].Stop(); timers[b].Start();
                            return (IntPtr)1;                               // hold the release back
                        }
                        if (pending[b]) {                                   // pressed again before the release counted: a bounce
                            pending[b] = false; timers[b].Stop(); Caught[b]++;
                            int g = (int)(now - pendAt[b]); if (g > MaxGap) MaxGap = g;
                            return (IntPtr)1;                               // drop the re-press too: the button stayed down
                        }
                        Presses[b]++;
                    }
                }
            }
        }
        return CallNextHookEx(hook, code, w, l);
    }
}
'@

$SPI_GETCL = 0x101E; $SPI_SETCL = 0x101F
function Get-ClickLock { $v = 0; [void][ClickSteady]::SystemParametersInfo($SPI_GETCL, 0, [ref]$v, 0); [bool]$v }
function Set-ClickLock([bool]$on) { [void][ClickSteady]::SystemParametersInfo($SPI_SETCL, 0, [IntPtr][int]$on, 3) }   # save + broadcast
$bl = $Buttons -contains 'Left'; $br = $Buttons -contains 'Right'; $bm = $Buttons -contains 'Middle'

switch ($Mode) {
'measure' {
    Write-Host "Measuring for $Seconds s. Now: hold the left button and drag around, click normally, double-click, drag again." -ForegroundColor Cyan
    Write-Host '(Nothing is blocked or changed during the test.)'
    [ClickSteady]::Start(0, $true, $true, $false, $true)
    $t = New-Object System.Windows.Forms.Timer; $t.Interval = $Seconds * 1000
    $t.add_Tick({ $t.Stop(); [System.Windows.Forms.Application]::ExitThread() }); $t.Start()
    [System.Windows.Forms.Application]::Run()
    [ClickSteady]::Stop()
    $ev = @([ClickSteady]::Events | ForEach-Object { $a = $_ -split ','; [pscustomobject]@{ b = @('Left', 'Right', 'Middle')[[int]$a[0]]; kind = $a[1]; ms = [long]$a[2]; gap = [long]$a[3] } })
    $L = @("Click Steady measure $((Get-Date).ToString('yyyy-MM-dd HH:mm')), $Seconds s, $(if (Get-ClickLock) { 'ClickLock ON' } else { 'ClickLock off' })")
    foreach ($b in 'Left', 'Right') {
        $mine = @($ev | Where-Object b -eq $b)
        $downs = @($mine | Where-Object kind -eq 'down')
        $bounces = @($downs | Where-Object { $_.gap -ge 0 -and $_.gap -lt 50 })        # re-closed within 50 ms of letting go
        $short = @($mine | Where-Object { $_.kind -eq 'up' -and $_.gap -lt 25 })        # released within 25 ms of pressing
        $L += "$b button: $($downs.Count) presses; $($bounces.Count) re-presses within 50 ms of a release (bounces)" +
              $(if ($bounces) { ", gaps $((($bounces | Sort-Object gap | ForEach-Object { "$($_.gap)ms" }) | Select-Object -First 12) -join ' ')" } else { '' }) +
              "; $($short.Count) presses shorter than 25 ms"
    }
    $worst = ($ev | Where-Object { $_.kind -eq 'down' -and $_.gap -ge 0 -and $_.gap -lt 50 } | Measure-Object gap -Maximum).Maximum
    $L += $(if ($worst) { "Verdict: the switch bounces. A hold-back of $([math]::Max(20, [int]$worst + 10)) ms would cover the longest one seen ($worst ms)." }
            else { 'Verdict: no bounces seen in this test. If drags still fail, try again with longer holds, or it is ClickLock / software.' })
    $L | ForEach-Object { Write-Host $_; Add-Content $LogFile $_ }
    return
}
'uninstall' {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'click-steady\.ps1' -and $_.ProcessId -ne $PID } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; Log "stopped the running copy ($($_.ProcessId))" }
    if (Test-Path $Lnk) { Remove-Item $Lnk -Force; Log 'removed the Startup shortcut' }
    if (Test-Path $StateFile) {
        $st = Get-Content $StateFile -Raw | ConvertFrom-Json
        Set-ClickLock ([bool]$st.clickLock); Log "ClickLock put back: $(if ($st.clickLock) { 'on' } else { 'off' })"
        Remove-Item $StateFile -Force
    }
    Log 'Click Steady removed.'
    return
}
'install' {
    if (-not (Test-Path $StateFile)) { @{ clickLock = (Get-ClickLock); when = (Get-Date).ToString('s') } | ConvertTo-Json | Set-Content $StateFile }
    if (Get-ClickLock) { Set-ClickLock $false; Log 'ClickLock turned off (it holds the button down after a long press and breaks drags; uninstall puts it back)' }
    $ws = New-Object -ComObject WScript.Shell
    $s = $ws.CreateShortcut($Lnk)
    $s.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $s.Arguments = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Mode run -DelayMs $DelayMs -Buttons $($Buttons -join ',')"
    $s.WorkingDirectory = $PSScriptRoot; $s.Description = 'Open Cruise Control: mouse switch debounce'; $s.Save()
    Log "Startup shortcut: $Lnk"
    Start-Process $s.TargetPath -ArgumentList $s.Arguments -WindowStyle Hidden
    Log "Click Steady started (hold-back $DelayMs ms, buttons $($Buttons -join ', '))."
    return
}
}

# ---- run (default): one copy per user, tray icon, log a summary every 10 minutes ------------------------------
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\OCC-ClickSteady', [ref]$created)
if (-not $created) { Write-Host 'Click Steady is already running (see the tray icon).'; return }
try { (Get-Process -Id $PID).PriorityClass = 'AboveNormal' } catch { }
[ClickSteady]::Start($DelayMs, $bl, $br, $bm, $false)
Log "running: hold-back $DelayMs ms on $($Buttons -join ', ')"

$icon = New-Object System.Windows.Forms.NotifyIcon
$icon.Icon = [System.Drawing.SystemIcons]::Shield; $icon.Visible = $true
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$miStat = $menu.Items.Add('...'); $miStat.Enabled = $false
$miPause = $menu.Items.Add('Pause')
$miExit = $menu.Items.Add('Exit')
function Update-Text {
    $c = [ClickSteady]::Caught
    $t = "Click Steady: $(if ([ClickSteady]::Paused) { 'PAUSED' } else { 'on' }), $($c[0] + $c[1] + $c[2]) bounces caught"
    $miStat.Text = $t; $icon.Text = $t.Substring(0, [math]::Min(63, $t.Length))
}
$miPause.add_Click({ [ClickSteady]::Paused = -not [ClickSteady]::Paused; $miPause.Text = $(if ([ClickSteady]::Paused) { 'Resume' } else { 'Pause' }); Update-Text })
$miExit.add_Click({ [System.Windows.Forms.Application]::ExitThread() })
$icon.ContextMenuStrip = $menu
$script:lastLogged = 0
$tick = New-Object System.Windows.Forms.Timer; $tick.Interval = 600000
$tick.add_Tick({
    Update-Text
    $c = [ClickSteady]::Caught; $n = $c[0] + $c[1] + $c[2]
    if ($n -ne $script:lastLogged) { $script:lastLogged = $n; Log "caught so far: left $($c[0]), right $($c[1]); longest bounce $([ClickSteady]::MaxGap) ms; skipped over admin windows $([ClickSteady]::Skipped[0] + [ClickSteady]::Skipped[1])" }
})
$tick.Start(); Update-Text
try { [System.Windows.Forms.Application]::Run() }
finally {
    [ClickSteady]::Stop(); $icon.Visible = $false; $icon.Dispose()
    $c = [ClickSteady]::Caught; Log "stopped: caught left $($c[0]), right $($c[1]); longest bounce $([ClickSteady]::MaxGap) ms"
    $mutex.ReleaseMutex()
}
