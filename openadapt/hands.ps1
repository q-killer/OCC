<#
  hands.ps1 - see and control Windows with nothing but what Windows already has. No downloads, nothing to install.
    UI Automation (find buttons and fields by name), SendInput (real mouse and keys), screenshots (.NET), and the
    Windows OCR engine (reading text off the screen: Citrix, remote desktops, apps with unnamed controls).

  powershell -NoProfile -ExecutionPolicy Bypass -File hands.ps1 -Serve            JSON lines on stdin/stdout (the agent)
  ... -Record -Out <folder>                       record what you do into <folder>\macro.json (stop: <folder>\stop)
  ... -RunMacro <macro.json> [-Params <json>] [-From <step>] [-StopFile <file>]   replay; JSON lines out; exit 4 = a step failed
  ... -SelfTest                                   checks every part on this PC with Notepad (about 20 seconds)

  Finding a target, in order (what makes a recorded step survive a box that moves or appears late):
    1 automation id  2 name + type  3 name, loosely (contains, any case)  4 anchor: the element of that type nearest to
    where it sat relative to a label ("To")  5 its text, read off the screen  6 its picture  7 its spot in the window.
  Every step waits for its target (up to the step's "wait" seconds) instead of fixed pauses. A target found by a
  later method is "healed": the step is updated with what found it, so the next run starts from the fix.
  Windows PowerShell 5.1 is required for OCR (Microsoft only exposes it to Windows PowerShell, not PowerShell 7).
  Windows blocks clicks and keys from a normal program into one running as administrator (UIPI): such windows are
  marked admin = true, so the agent says so instead of clicking at them. Run under admin-task.ps1, nothing is blocked.
#>
[CmdletBinding()]
param([switch]$Serve, [switch]$Record, [string]$Out, [string]$RunMacro, [string]$Params, [int]$From = 1,
      [string]$StopFile, [switch]$SelfTest)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8; [Console]::InputEncoding = [Text.Encoding]::UTF8 } catch { }

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, WindowsBase, System.Windows.Forms, System.Drawing
# C# 5 only (Windows PowerShell 5.1 compiles with the .NET Framework compiler).
Add-Type -ReferencedAssemblies System.Drawing, System.Windows.Forms, Accessibility -TypeDefinition @'
using System;
using System.Text;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Threading;

public static class OccNative {
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
    [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT { public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] public struct HARDWAREINPUT { public uint uMsg; public ushort wParamL; public ushort wParamH; }
    [StructLayout(LayoutKind.Explicit)] public struct InputUnion { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; [FieldOffset(0)] public HARDWAREINPUT hi; }
    [StructLayout(LayoutKind.Sequential)] public struct INPUT { public uint type; public InputUnion U; }

    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] inputs, int size);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern IntPtr SetProcessDpiAwarenessContext(IntPtr v);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();

    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr p, uint access, out IntPtr t);
    [DllImport("advapi32.dll")] static extern bool GetTokenInformation(IntPtr t, int cls, out int info, int len, out int ret);

    // Is that process running as administrator? Windows won't let a normal program send it clicks or keys (UIPI).
    // From a normal process an elevated one's token can't be opened at all, which is the answer too.
    public static bool IsElevated(int pid) {
        IntPtr p = OpenProcess(0x1000, false, pid);              // PROCESS_QUERY_LIMITED_INFORMATION
        if (p == IntPtr.Zero) return false;                      // gone, or a protected system process: not our concern
        try {
            IntPtr t;
            if (!OpenProcessToken(p, 0x8, out t)) return Marshal.GetLastWin32Error() == 5;   // TOKEN_QUERY; 5 = access denied
            try { int e, r; return GetTokenInformation(t, 20, out e, 4, out r) && e != 0; }   // TokenElevation
            finally { CloseHandle(t); }
        } finally { CloseHandle(p); }
    }
    public static bool SelfElevated() { return IsElevated(System.Diagnostics.Process.GetCurrentProcess().Id); }

    public static void DpiAware() {
        // Physical pixels everywhere, so UI Automation, the mouse and screenshots agree on every scaling setting.
        try { if (SetProcessDpiAwarenessContext(new IntPtr(-4)) != IntPtr.Zero) return; } catch { }
        try { SetProcessDPIAware(); } catch { }
    }

    static INPUT Key(ushort vk, ushort scan, uint flags) {
        INPUT i = new INPUT(); i.type = 1; i.U.ki.wVk = vk; i.U.ki.wScan = scan; i.U.ki.dwFlags = flags; return i;
    }
    static INPUT Mouse(uint flags, uint data) {
        INPUT i = new INPUT(); i.type = 0; i.U.mi.dwFlags = flags; i.U.mi.mouseData = data; return i;
    }
    static bool IsExtended(ushort vk) {
        return (vk >= 0x21 && vk <= 0x2E) || vk == 0x5B || vk == 0x5C || vk == 0x5D || vk == 0x6F || vk == 0x90;
    }
    public static void Click(int x, int y, string button, int clicks) {
        SetCursorPos(x, y); Thread.Sleep(40);
        uint down = 0x0002, up = 0x0004;                                  // left
        if (button == "right") { down = 0x0008; up = 0x0010; }
        if (button == "middle") { down = 0x0020; up = 0x0040; }
        for (int c = 0; c < Math.Max(1, clicks); c++) {
            SendInput(1, new INPUT[] { Mouse(down, 0) }, Marshal.SizeOf(typeof(INPUT)));
            Thread.Sleep(35);                                                  // held briefly, like a finger: some apps need it
            SendInput(1, new INPUT[] { Mouse(up, 0) }, Marshal.SizeOf(typeof(INPUT)));
            Thread.Sleep(c + 1 < clicks ? 50 : 20);
        }
    }
    public static void Wheel(int x, int y, int notches) {
        if (x >= 0) SetCursorPos(x, y);
        INPUT[] a = new INPUT[] { Mouse(0x0800, unchecked((uint)(notches * 120))) };
        SendInput(1, a, Marshal.SizeOf(typeof(INPUT)));
    }
    // keys: virtual-key codes, pressed in order and released in reverse ("ctrl+shift+s" = 0x11, 0x10, 0x53)
    public static void Chord(ushort[] vks) {
        List<INPUT> a = new List<INPUT>();
        foreach (ushort vk in vks) a.Add(Key(vk, 0, IsExtended(vk) ? 1u : 0u));
        for (int i = vks.Length - 1; i >= 0; i--) a.Add(Key(vks[i], 0, (IsExtended(vks[i]) ? 1u : 0u) | 2u));
        SendInput((uint)a.Count, a.ToArray(), Marshal.SizeOf(typeof(INPUT)));
    }
    public static void Text(string s) {
        List<INPUT> a = new List<INPUT>();
        foreach (char ch in s) {
            if (ch == '\r') continue;
            if (ch == '\n') { a.Add(Key(0x0D, 0, 0)); a.Add(Key(0x0D, 0, 2)); continue; }
            a.Add(Key(0, ch, 4)); a.Add(Key(0, ch, 4 | 2));                 // KEYEVENTF_UNICODE: any character, any layout
        }
        for (int i = 0; i < a.Count; i += 64) {                               // in batches, so slow apps keep up
            int n = Math.Min(64, a.Count - i);
            INPUT[] b = a.GetRange(i, n).ToArray();
            SendInput((uint)n, b, Marshal.SizeOf(typeof(INPUT)));
            Thread.Sleep(15);
        }
    }
    // ---- classic Win32 / WinForms controls: the .NET UI Automation client sees them only as unnamed panes, so their
    // type, name and value come from MSAA (oleacc.dll + Microsoft's Accessibility.dll), as screen readers read them.
    [DllImport("oleacc.dll")] static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint id, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out object acc);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr w, StringBuilder l, uint flags, uint ms, out IntPtr res);
    [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr w, IntPtr l, uint flags, uint ms, out IntPtr res);
    static string Role(int r) {
        switch (r) {
            case 41: return "Text"; case 42: return "Edit"; case 43: return "Button"; case 44: return "CheckBox"; case 45: return "RadioButton";
            case 46: return "ComboBox"; case 33: return "List"; case 34: return "ListItem"; case 30: return "Hyperlink"; case 12: return "MenuItem";
            case 11: return "Menu"; case 2: return "MenuBar"; case 37: return "TabItem"; case 60: return "Tab"; case 36: return "TreeItem";
            case 35: return "Tree"; case 40: return "Image"; case 15: return "Document"; case 56: return "SplitButton"; case 57: return "SplitButton";
            case 52: return "Spinner"; case 51: return "Slider"; case 20: return "Group"; case 22: return "ToolBar"; case 23: return "StatusBar";
            case 24: return "Table"; case 25: return "HeaderItem"; case 29: return "DataItem"; case 48: return "ProgressBar";
        }
        return "";
    }
    // { type, name, value, password "1"/"0", unavailable "1"/"0", has a value "1"/"0" } or null
    public static string[] Msaa(long hwnd) {
        try {
            Guid iid = new Guid("618736E0-3C3D-11CF-810C-00AA00389B71"); object o;
            if (AccessibleObjectFromWindow(new IntPtr(hwnd), 0xFFFFFFFC, ref iid, out o) != 0 || o == null) return null;
            Accessibility.IAccessible a = o as Accessibility.IAccessible;
            if (a == null) return null;
            string role = "", name = "", val = null; int state = 0;
            try { object r = a.get_accRole(0); if (r is int) role = Role((int)r); } catch { }
            try { name = a.get_accName(0) ?? ""; } catch { }
            try { val = a.get_accValue(0); } catch { }
            try { object st = a.get_accState(0); if (st is int) state = (int)st; } catch { }
            return new string[] { role, name, val ?? "", (state & 0x20000000) != 0 ? "1" : "0", (state & 1) != 0 ? "1" : "0", val == null ? "0" : "1" };
        } catch { return null; }
    }
    // What a classic box holds (WM_GETTEXT; Windows copies it across processes for standard controls).
    public static string WindowText(long hwnd) {
        IntPtr res; IntPtr h = new IntPtr(hwnd);
        if (SendMessageTimeout(h, 0x000E, IntPtr.Zero, IntPtr.Zero, 2, 1000, out res) == IntPtr.Zero) return null;
        int n = (int)res.ToInt64(); if (n < 0 || n > 1000000) return null;
        StringBuilder sb = new StringBuilder(n + 1);
        if (SendMessageTimeout(h, 0x000D, new IntPtr(n + 1), sb, 2, 1000, out res) == IntPtr.Zero) return null;
        return sb.ToString();
    }
    public static bool Front(IntPtr h) {
        if (h == IntPtr.Zero) return false;
        if (IsIconic(h)) ShowWindow(h, 9);
        IntPtr fg = GetForegroundWindow();
        if (fg == h) return true;
        uint t1 = GetWindowThreadProcessId(fg, IntPtr.Zero), t2 = GetCurrentThreadId();
        AttachThreadInput(t1, t2, true);
        BringWindowToTop(h); SetForegroundWindow(h);
        AttachThreadInput(t1, t2, false);
        return GetForegroundWindow() == h;
    }

    // ---- screenshots and picture matching
    public static Bitmap Grab(int x, int y, int w, int h) {
        Bitmap b = new Bitmap(Math.Max(1, w), Math.Max(1, h), PixelFormat.Format24bppRgb);
        using (Graphics g = Graphics.FromImage(b)) { g.CopyFromScreen(x, y, 0, 0, new Size(Math.Max(1, w), Math.Max(1, h))); }
        return b;
    }
    // The whole screen as a 64x36 grey thumbnail: cheap enough to compare 4 times a second.
    public static byte[] Thumb() {
        Rectangle v = System.Windows.Forms.SystemInformation.VirtualScreen;
        using (Bitmap full = Grab(v.X, v.Y, v.Width, v.Height))
        using (Bitmap small = new Bitmap(64, 36, PixelFormat.Format24bppRgb)) {
            using (Graphics g = Graphics.FromImage(small)) { g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.Bilinear; g.DrawImage(full, 0, 0, 64, 36); }
            int w, h; return Gray(small, 1, out w, out h);
        }
    }
    public static double Diff(byte[] a, byte[] b) {
        if (a == null || b == null || a.Length != b.Length) return 99;
        long s = 0; for (int i = 0; i < a.Length; i++) s += Math.Abs(a[i] - b[i]);
        return (double)s / a.Length;
    }
    static byte[] Gray(Bitmap src, int f, out int w, out int h) {
        w = src.Width / f; h = src.Height / f;
        byte[] g = new byte[Math.Max(1, w * h)];
        BitmapData d = src.LockBits(new Rectangle(0, 0, src.Width, src.Height), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
        try {
            byte[] row = new byte[d.Stride * src.Height];
            Marshal.Copy(d.Scan0, row, 0, row.Length);
            for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
                int o = (y * f) * d.Stride + (x * f) * 3;
                g[y * w + x] = (byte)((row[o] * 29 + row[o + 1] * 150 + row[o + 2] * 77) >> 8);
            }
        } finally { src.UnlockBits(d); }
        return g;
    }
    // Where the picture in needleFile best matches inside the screen area: "x,y,score" (screen centre; score 0 = exact,
    // ~0-12 a good match, higher = poor). Coarse pass at quarter size, then exact around the best spot.
    public static string FindImage(string needleFile, int ax, int ay, int aw, int ah) {
        using (Bitmap nd0 = new Bitmap(needleFile))
        using (Bitmap nd = nd0.Clone(new Rectangle(0, 0, nd0.Width, nd0.Height), PixelFormat.Format24bppRgb))
        using (Bitmap hay = Grab(ax, ay, aw, ah)) {
            if (nd.Width > hay.Width || nd.Height > hay.Height) return "";
            int f = 4, hw, hh, nw, nh;
            byte[] H = Gray(hay, f, out hw, out hh), N = Gray(nd, f, out nw, out nh);
            if (nw < 2 || nh < 2) f = 1;
            if (f == 1) { H = Gray(hay, 1, out hw, out hh); N = Gray(nd, 1, out nw, out nh); }
            long best = long.MaxValue; int bx = 0, by = 0;
            for (int y = 0; y + nh <= hh; y++) for (int x = 0; x + nw <= hw; x++) {
                long s = 0;
                for (int j = 0; j < nh && s < best; j++) { int hr = (y + j) * hw + x, nr = j * nw; for (int i = 0; i < nw; i++) s += Math.Abs(H[hr + i] - N[nr + i]); }
                if (s < best) { best = s; bx = x; by = y; }
            }
            int fx = bx * f, fy = by * f;
            if (f > 1) {                                                         // refine at full size
                byte[] H1 = Gray(hay, 1, out hw, out hh), N1 = Gray(nd, 1, out nw, out nh);
                best = long.MaxValue; int rx = fx, ry = fy;
                for (int y = Math.Max(0, fy - f); y <= Math.Min(hh - nh, fy + f); y++) for (int x = Math.Max(0, fx - f); x <= Math.Min(hw - nw, fx + f); x++) {
                    long s = 0;
                    for (int j = 0; j < nh && s < best; j++) { int hr = (y + j) * hw + x, nr = j * nw; for (int i = 0; i < nw; i++) s += Math.Abs(H1[hr + i] - N1[nr + i]); }
                    if (s < best) { best = s; rx = x; ry = y; }
                }
                fx = rx; fy = ry;
            }
            double score = (double)best / Math.Max(1, nd.Width * nd.Height);
            return (ax + fx + nd.Width / 2) + "," + (ay + fy + nd.Height / 2) + "," + score.ToString("0.0", System.Globalization.CultureInfo.InvariantCulture);
        }
    }

    // ---- the recorder's eyes: polls the mouse buttons and a few special keys. No hook, and ordinary typing is never
    // read (text is taken from the field afterwards), so nothing here can log keystrokes or passwords.
    public static ConcurrentQueue<string> Events = new ConcurrentQueue<string>();
    static volatile bool polling;
    static string cropDir;
    static int cropN;
    public static void StartPolling(string dir) {
        cropDir = dir; polling = true;
        Thread t = new Thread(Poll); t.IsBackground = true; t.Start();
    }
    public static void StopPolling() { polling = false; }
    static bool Down(int vk) { return (GetAsyncKeyState(vk) & 0x8000) != 0; }
    // The macro RECORDER (hands.ps1 -Record, started only when the person presses Record). It polls the mouse buttons
    // and a few keys so a recorded task can be replayed. It is deliberately NOT a keylogger:
    //  - typed text is never read from the keyboard: only Enter, Tab, Esc, Delete, Page/Home/End, arrows and F1-F12,
    //    and letters/digits only while Ctrl, Alt or Win is held (shortcuts like Ctrl+S);
    //  - what a field holds is read from the field itself when you leave it, and never from a password box;
    //  - it stops when the recording stops, and everything stays in the local macro.json the person can read and edit.
    // Nothing is sent anywhere.
    static void Poll() {
        int[] special = new int[] { 0x0D, 0x09, 0x1B, 0x2E, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28,
                                    0x70, 0x71, 0x72, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x7B };
        bool[] was = new bool[256];
        while (polling) {
            for (int b = 1; b <= 2; b++) {                                    // 1 = left, 2 = right button
                bool d = Down(b);
                if (d && !was[b]) {
                    POINT p; GetCursorPos(out p);
                    string crop = "";
                    try {                                                     // the spot as it looked when you clicked
                        cropN++; crop = cropDir + "\\crop" + cropN.ToString("000") + ".png";
                        using (Bitmap bm = Grab(p.X - 60, p.Y - 18, 120, 36)) bm.Save(crop, ImageFormat.Png);
                    } catch { crop = ""; }
                    Events.Enqueue("click|" + (b == 1 ? "left" : "right") + "|" + p.X + "|" + p.Y + "|" + Environment.TickCount + "|" + crop);
                }
                was[b] = d;
            }
            bool ctrl = Down(0x11), alt = Down(0x12), shift = Down(0x10), win = Down(0x5B) || Down(0x5C);
            string mods = (ctrl ? "ctrl+" : "") + (alt ? "alt+" : "") + (shift ? "shift+" : "") + (win ? "win+" : "");
            foreach (int vk in special) {
                bool d = Down(vk);
                if (d && !was[vk]) Events.Enqueue("key|" + mods + Name(vk) + "|" + Environment.TickCount);
                was[vk] = d;
            }
            if (ctrl || alt || win) {                                         // shortcuts only: ctrl+n, alt+s, win+r
                for (int vk = 0x30; vk <= 0x5A; vk++) {
                    if (vk > 0x39 && vk < 0x41) continue;
                    bool d = Down(vk);
                    if (d && !was[vk]) Events.Enqueue("key|" + mods + ((char)vk).ToString().ToLower() + "|" + Environment.TickCount);
                    was[vk] = d;
                }
            } else {
                for (int vk = 0x30; vk <= 0x5A; vk++) was[vk] = false;
            }
            Thread.Sleep(12);
        }
    }
    static string Name(int vk) {
        switch (vk) {
            case 0x0D: return "enter"; case 0x09: return "tab"; case 0x1B: return "esc"; case 0x2E: return "delete";
            case 0x21: return "pageup"; case 0x22: return "pagedown"; case 0x23: return "end"; case 0x24: return "home";
            case 0x25: return "left"; case 0x26: return "up"; case 0x27: return "right"; case 0x28: return "down";
        }
        if (vk >= 0x70 && vk <= 0x7B) return "f" + (vk - 0x6F);
        return "vk" + vk;
    }
}
'@
[OccNative]::DpiAware()
$script:SelfAdmin = [OccNative]::SelfElevated()        # admin mode (admin-task.ps1): nothing is out of reach

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]
$CT = [System.Windows.Automation.ControlType]
$Walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
$Interactive = 'Button', 'Edit', 'ComboBox', 'CheckBox', 'RadioButton', 'Hyperlink', 'ListItem', 'MenuItem', 'TabItem', 'TreeItem',
               'DataItem', 'Document', 'SplitButton', 'Spinner', 'Slider', 'MenuBar', 'Menu', 'Text', 'HeaderItem', 'Image'
$ProcNames = @{}
. (Join-Path $PSScriptRoot 'logins.ps1')                  # saved sign-ins (Credential Manager); filled in by type_login

# ---- elements ----------------------------------------------------------------------------------------------------
function Get-ProcName([int]$procId) {
    if (-not $ProcNames.ContainsKey($procId)) { $ProcNames[$procId] = try { (Get-Process -Id $procId -ErrorAction Stop).ProcessName } catch { '' } }
    $ProcNames[$procId]
}
function Get-TopWindow($el) {
    $cur = $el; $root = $AE::RootElement
    for ($i = 0; $i -lt 60 -and $cur; $i++) {
        $p = try { $Walker.GetParent($cur) } catch { $null }
        if (-not $p -or $p -eq $root -or [System.Windows.Automation.Automation]::Compare($p, $root)) { return $cur }
        $cur = $p
    }
    $cur
}
function Get-TypeName($ct) { ([string]$ct.ProgrammaticName) -replace '^ControlType\.', '' }
function Get-Info($el, [switch]$Cached) {
    $c = if ($Cached) { $el.Cached } else { $el.Current }
    $r = $c.BoundingRectangle
    $o = [ordered]@{ name = [string]$c.Name; type = (Get-TypeName $c.ControlType); aid = [string]$c.AutomationId; cls = [string]$c.ClassName
                     x = 0; y = 0; w = 0; h = 0 }
    if (-not $r.IsEmpty -and -not [double]::IsInfinity($r.X)) { $o.x = [int]$r.X; $o.y = [int]$r.Y; $o.w = [int]$r.Width; $o.h = [int]$r.Height }
    $o.hwnd = [int64]$c.NativeWindowHandle
    $o.password = [bool]$c.IsPassword
    $o.enabled = [bool]$c.IsEnabled
    # A classic control the .NET client can only call a "Pane": ask MSAA what it really is.
    if ($o.type -eq 'Pane' -and $o.hwnd) {
        $m = [OccNative]::Msaa($o.hwnd)
        if ($m -and $m[0]) { $o.type = $m[0]; if ($m[1]) { $o.name = $m[1] }; if ($m[3] -eq '1') { $o.password = $true }; if ($m[4] -eq '1') { $o.enabled = $false } }
    }
    $o
}
function Get-Center($info) { @([int]($info.x + $info.w / 2), [int]($info.y + $info.h / 2)) }
function Get-WindowInfo($win) {
    $c = $win.Current
    $i = [ordered]@{ title = [string]$c.Name; process = (Get-ProcName $c.ProcessId); handle = [int64]$c.NativeWindowHandle }
    # Runs as administrator while we don't: Windows blocks our clicks and keys there (admin mode lifts that).
    if (-not $script:SelfAdmin -and [OccNative]::IsElevated([int]$c.ProcessId)) { $i.admin = $true }
    $i
}
# A File Explorer window to reuse, front-most first: the one already showing $Path, else the front-most one, moved
# to $Path. $null when none is open (then a new one is started as usual).
function Use-ExplorerWindow([string]$Path) {
    $order = @{}; $i = 0
    foreach ($w in Get-TopWindows) { try { $order[[int64]$w.Current.NativeWindowHandle] = $i++ } catch { } }
    $sh = New-Object -ComObject Shell.Application
    $ex = @(@($sh.Windows()) | Where-Object { try { [string]$_.FullName -match '\\explorer\.exe$' } catch { $false } } |
            Sort-Object { $h = [int64]$_.HWND; if ($order.ContainsKey($h)) { $order[$h] } else { 9999 } })
    if (-not $ex.Count) { return $null }
    $w = $ex[0]; $how = 'brought the open File Explorer window forward'
    if ($Path) {
        $same = $ex | Where-Object { try { ([string]$_.Document.Folder.Self.Path).TrimEnd('\') -ieq $Path.TrimEnd('\') } catch { $false } } | Select-Object -First 1
        if ($same) { $w = $same; $how = 'already open in File Explorer' }
        else { $w.Navigate2($Path); $how = 'shown in the File Explorer window that was open' }
    }
    $null = [OccNative]::Front([IntPtr][int64]$w.HWND)
    @{ how = $how }
}
function Get-TopWindows {
    @($AE::RootElement.FindAll($TS::Children, [System.Windows.Automation.Condition]::TrueCondition) | Where-Object {
        try { $_.Current.Name -and -not $_.Current.IsOffscreen } catch { $false } })
}
# The window a step belongs to: same title, else the same program's window whose title shares the most words
# (Outlook's "Untitled - Message (HTML)" vs "Re: Quote - Message (HTML)"), else the front window.
function Find-Window($spec) {
    $fg = try { $AE::FromHandle([OccNative]::GetForegroundWindow()) } catch { $null }
    if (-not $spec -or (-not $spec.title -and -not $spec.process)) { return $fg }
    $best = $null; $bestScore = 0
    foreach ($w in Get-TopWindows) {
        $c = $w.Current; $score = 0
        $proc = Get-ProcName $c.ProcessId
        if ($spec.process -and $proc -ne $spec.process) { continue }
        if ($c.Name -eq $spec.title) { $score = 100 }
        else {
            $a = @(([string]$spec.title).ToLower() -split '[^a-z0-9]+' | Where-Object { $_.Length -gt 1 })
            $b = @(([string]$c.Name).ToLower() -split '[^a-z0-9]+' | Where-Object { $_.Length -gt 1 })
            $score = 10 + @($a | Where-Object { $b -contains $_ }).Count
        }
        if (-not $spec.process -and $score -lt 11) { continue }       # a title alone must share a word: never just any window
        if ($fg -and [System.Windows.Automation.Automation]::Compare($w, $fg)) { $score += 5 }
        if ($score -gt $bestScore) { $best = $w; $bestScore = $score }
    }
    $best
}
function New-Cache {
    $cr = New-Object System.Windows.Automation.CacheRequest
    foreach ($p in $AE::NameProperty, $AE::ControlTypeProperty, $AE::AutomationIdProperty, $AE::ClassNameProperty,
                   $AE::BoundingRectangleProperty, $AE::IsOffscreenProperty, $AE::IsPasswordProperty, $AE::IsEnabledProperty,
                   $AE::NativeWindowHandleProperty) { $cr.Add($p) }
    $cr
}
# Everything worth knowing about in a window, in one round trip (cached properties).
function Get-Elements($win, [int]$max = 250, [string]$alsoType) {
    if (-not $win) { return }
    $types = @($Interactive) + @('Pane') + @($(if ($alsoType -and $alsoType -notin $Interactive -and $alsoType -ne 'Pane' -and $CT::$alsoType) { $alsoType }))
    $conds = @($types | ForEach-Object { New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $CT::$_) })
    $cond = New-Object System.Windows.Automation.OrCondition(, [System.Windows.Automation.Condition[]]$conds)
    $cr = New-Cache; $cr.Push()
    try { $all = $win.FindAll($TS::Descendants, $cond) } finally { $cr.Pop() }
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($e in $all) {
        if ($out.Count -ge $max) { break }
        $c = $e.Cached
        if ($c.IsOffscreen) { continue }
        $i = Get-Info $e -Cached
        if ($i.w -le 0 -or $i.h -le 0) { continue }
        if ($i.type -in 'Text', 'Image' -and -not $i.name) { continue }
        if ($i.type -notin $Interactive -and $i.type -ne $alsoType) { continue }
        $out.Add($i)
    }
    $out.ToArray()
}

# ---- screen pictures and text ----------------------------------------------------------------------------------
function Save-Shot([string]$path, $rect, $marks) {
    if (-not $rect) { $v = [System.Windows.Forms.SystemInformation]::VirtualScreen; $rect = @{ x = $v.X; y = $v.Y; w = $v.Width; h = $v.Height } }
    $bm = [OccNative]::Grab($rect.x, $rect.y, $rect.w, $rect.h)
    try {
        if ($marks) {
            $g = [System.Drawing.Graphics]::FromImage($bm)
            $font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
            $bg = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(230, 255, 0, 170))
            foreach ($m in $marks) {
                $cx = [int]($m.x + $m.w / 2) - $rect.x; $cy = [int]($m.y + $m.h / 2) - $rect.y
                $label = [string]$m.n; $sz = $g.MeasureString($label, $font)
                $g.FillRectangle($bg, $cx - 2, $cy - 8, $sz.Width + 2, 16)
                $g.DrawString($label, $font, [System.Drawing.Brushes]::White, $cx - 1, $cy - 8)
            }
            $g.Dispose()
        }
        $fmt = if ($path -match '\.jpe?g$') { [System.Drawing.Imaging.ImageFormat]::Jpeg } else { [System.Drawing.Imaging.ImageFormat]::Png }
        $bm.Save($path, $fmt)
    } finally { $bm.Dispose() }
    $path
}
$script:Ocr = $null
function Initialize-Ocr {
    if ($script:Ocr) { return }
    if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Reading the screen needs Windows PowerShell 5.1 (Windows OCR is not available to PowerShell 7).' }
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
    $null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
    $null = [Windows.Foundation.IAsyncOperation`1, Windows.Foundation, ContentType = WindowsRuntime]
    $null = [Windows.Graphics.Imaging.SoftwareBitmap, Windows.Foundation, ContentType = WindowsRuntime]
    $null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics, ContentType = WindowsRuntime]
    $null = [Windows.Storage.Streams.RandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
    $asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
    if (-not $engine) { throw 'Windows has no OCR language installed for your display language (Settings > Time & language > Language: add the language features).' }
    $script:Ocr = @{ AsTask = $asTask; Engine = $engine }
}
function Wait-WinRT($op, [Type]$type) {
    $task = $script:Ocr.AsTask.MakeGenericMethod($type).Invoke($null, @($op))
    $null = $task.Wait(-1); $task.Result
}
# Text on the screen (or part of it): lines with their screen rectangles.
function Read-Screen($rect) {
    Initialize-Ocr
    if (-not $rect) { $v = [System.Windows.Forms.SystemInformation]::VirtualScreen; $rect = @{ x = $v.X; y = $v.Y; w = $v.Width; h = $v.Height } }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "occ-ocr-$PID.png"
    $null = Save-Shot $tmp $rect $null
    try {
        $file = Wait-WinRT ([Windows.Storage.StorageFile]::GetFileFromPathAsync($tmp)) ([Windows.Storage.StorageFile])
        $stream = Wait-WinRT ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
        $decoder = Wait-WinRT ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $bmp = Wait-WinRT ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        $res = Wait-WinRT ($script:Ocr.Engine.RecognizeAsync($bmp)) ([Windows.Media.Ocr.OcrResult])
        $stream.Dispose()
        @($res.Lines | ForEach-Object {
            $ws = @($_.Words)
            $x1 = ($ws | ForEach-Object { $_.BoundingRect.X } | Measure-Object -Minimum).Minimum
            $y1 = ($ws | ForEach-Object { $_.BoundingRect.Y } | Measure-Object -Minimum).Minimum
            $x2 = ($ws | ForEach-Object { $_.BoundingRect.X + $_.BoundingRect.Width } | Measure-Object -Maximum).Maximum
            $y2 = ($ws | ForEach-Object { $_.BoundingRect.Y + $_.BoundingRect.Height } | Measure-Object -Maximum).Maximum
            [ordered]@{ name = [string]$_.Text; type = 'ScreenText'; aid = ''; cls = ''; x = [int]($rect.x + $x1); y = [int]($rect.y + $y1)
                        w = [int]($x2 - $x1); h = [int]($y2 - $y1)
                        words = @($ws | ForEach-Object { [ordered]@{ t = [string]$_.Text; x = [int]($rect.x + $_.BoundingRect.X); y = [int]($rect.y + $_.BoundingRect.Y); w = [int]$_.BoundingRect.Width; h = [int]$_.BoundingRect.Height } }) }
        })
    } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}
function Get-WinRect($win) {
    if (-not $win) { return $null }
    $r = $win.Current.BoundingRectangle
    if ($r.IsEmpty) { return $null }
    @{ x = [int]$r.X; y = [int]$r.Y; w = [int]$r.Width; h = [int]$r.Height }
}

# ---- finding a target: the locator chain ----------------------------------------------------------------------
function Test-Name([string]$have, [string]$want, [switch]$Loose) {
    if (-not $want) { return $true }
    if ($have -eq $want) { return $true }
    if (-not $Loose) { return $false }
    $h = $have.Trim().ToLower(); $w = $want.Trim().ToLower()
    $h.Length -gt 0 -and ($h.Contains($w) -or $w.Contains($h) -or ($h -replace '[^a-z0-9]', '') -eq ($w -replace '[^a-z0-9]', ''))
}
# Quick methods (1-4), tried every quarter second while waiting.
function Find-Quick($t, $win) {
    $els = @(Get-Elements $win 600 $t.type)
    if ($t.aid) {
        $m = @($els | Where-Object { $_.aid -eq $t.aid -and (-not $t.type -or $_.type -eq $t.type) })
        if ($m.Count) { return @{ el = $m[[math]::Min([int]$t.index, $m.Count - 1)]; how = 'id' } }
    }
    if ($t.name) {
        $m = @($els | Where-Object { $_.name -eq $t.name -and (-not $t.type -or $_.type -eq $t.type) })
        if ($m.Count) { return @{ el = $m[[math]::Min([int]$t.index, $m.Count - 1)]; how = 'name' } }
        $m = @($els | Where-Object { (Test-Name $_.name $t.name -Loose) -and (-not $t.type -or $_.type -eq $t.type) })
        if ($m.Count -eq 1) { return @{ el = $m[0]; how = 'name (loose)' } }
    }
    if ($t.anchor -and $t.anchor.name) {
        # The label: an exact name first, then a loose one; never a box (a box can carry its label's name as its own).
        $labels = @($els | Where-Object { $_.type -notin 'Edit', 'Document', 'ComboBox' })
        $a = @($labels | Where-Object { $_.name -eq $t.anchor.name } | Select-Object -First 1)
        if (-not $a) { $a = @($labels | Where-Object { Test-Name $_.name $t.anchor.name -Loose } | Select-Object -First 1) }
        if ($a) {
            $ac = Get-Center $a[0]; $wantX = $ac[0] + [int]$t.anchor.dx; $wantY = $ac[1] + [int]$t.anchor.dy
            $cands = @($els | Where-Object { (-not $t.type -or $_.type -eq $t.type) -and -not ($_.x -eq $a[0].x -and $_.y -eq $a[0].y -and $_.type -eq $a[0].type) })
            $best = $null; $bd = 1e9
            foreach ($c in $cands) { $cc = Get-Center $c; $d = [math]::Abs($cc[0] - $wantX) + [math]::Abs($cc[1] - $wantY); if ($d -lt $bd) { $bd = $d; $best = $c } }
            if ($best -and $bd -lt 250) { return @{ el = $best; how = "next to '$($a[0].name)'" } }
        }
    }
    $null
}
# Slow methods (5-7), tried once the quick ones have had their time.
function Find-Slow($t, $win) {
    $wr = Get-WinRect $win
    if ($t.text -and $PSVersionTable.PSEdition -eq 'Desktop') {
        try {
            foreach ($l in Read-Screen $wr) {
                if (Test-Name $l.name $t.text -Loose) { return @{ el = $l; how = 'text on screen' } }
                foreach ($w in $l.words) { if (Test-Name $w.t $t.text -Loose) { return @{ el = [ordered]@{ name = $w.t; type = 'ScreenText'; x = $w.x; y = $w.y; w = $w.w; h = $w.h }; how = 'text on screen' } } }
            }
        } catch { }
    }
    if ($t.image -and (Test-Path $t.image) -and $wr) {
        try {
            $r = [OccNative]::FindImage($t.image, $wr.x, $wr.y, $wr.w, $wr.h) -split ','
            if ($r.Count -eq 3 -and [double]$r[2] -lt 14) { return @{ el = [ordered]@{ name = ''; type = 'Picture'; x = [int]$r[0] - 1; y = [int]$r[1] - 1; w = 2; h = 2 }; how = "picture (difference $($r[2]))" } }
        } catch { }
    }
    if ($t.rel -and $wr) {
        return @{ el = [ordered]@{ name = ''; type = 'Position'; x = [int]($wr.x + $wr.w * [double]$t.rel.fx) - 1; y = [int]($wr.y + $wr.h * [double]$t.rel.fy) - 1; w = 2; h = 2 }; how = 'position in the window (a guess)' }
    }
    $null
}
function Find-Target($t, [double]$wait = 8) {
    $deadline = (Get-Date).AddSeconds([math]::Max(0.5, $wait))
    $win = $null
    do {
        $win = Find-Window $t.window
        if ($win) { $f = Find-Quick $t $win; if ($f) { $f.win = $win; return $f } }
        if (Test-Stop) { return $null }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    if ($win) { $f = Find-Slow $t $win; if ($f) { $f.win = $win; return $f } }
    $null
}

# ---- doing --------------------------------------------------------------------------------------------------------
$Vk = @{ ctrl = 0x11; control = 0x11; shift = 0x10; alt = 0x12; win = 0x5B; windows = 0x5B; enter = 0x0D; return = 0x0D; tab = 0x09
         esc = 0x1B; escape = 0x1B; space = 0x20; backspace = 0x08; delete = 0x2E; del = 0x2E; insert = 0x2D; home = 0x24; end = 0x23
         pageup = 0x21; pagedown = 0x22; pgup = 0x21; pgdn = 0x22; left = 0x25; up = 0x26; right = 0x27; down = 0x28; menu = 0x5D; apps = 0x5D }
1..12 | ForEach-Object { $Vk["f$_"] = 0x6F + $_ }
function Send-Keys([string]$keys) {
    $codes = foreach ($k in ($keys.ToLower() -split '\+')) {
        $k = $k.Trim()
        if ($Vk.ContainsKey($k)) { [uint16]$Vk[$k] }
        elseif ($k.Length -eq 1 -and $k -match '[a-z0-9]') { [uint16][char]$k.ToUpper() }
        else { throw "Unknown key '$k' in '$keys'." }
    }
    [OccNative]::Chord([uint16[]]@($codes))
    if ($keys -match 'esc') { $script:OwnEsc = (Get-Date).AddSeconds(1) }
}
function Invoke-Point($win, $x, $y, [string]$button = 'left', [int]$clicks = 1) {
    if ($win) { $null = [OccNative]::Front([IntPtr][int64]$win.Current.NativeWindowHandle); Start-Sleep -Milliseconds 80 }
    [OccNative]::Click($x, $y, $button, $clicks)
}
function Invoke-Click($t, [double]$wait = 8, [string]$button = 'left', [int]$clicks = 1) {
    $f = Find-Target $t $wait
    if (-not $f) { throw "Couldn't find $(Format-Target $t) within $wait s." }
    $c = Get-Center $f.el
    Invoke-Point $f.win $c[0] $c[1] $button $clicks
    $f
}
function Invoke-Type($t, [string]$text, [bool]$enter, [bool]$clear = $true, [double]$wait = 8) {
    $f = $null
    if ($t) {
        $f = Find-Target $t $wait
        if (-not $f) { throw "Couldn't find $(Format-Target $t) within $wait s." }
        $c = Get-Center $f.el
        Invoke-Point $f.win $c[0] $c[1]
        Start-Sleep -Milliseconds 120
        if ($clear) { Send-Keys 'ctrl+a'; Start-Sleep -Milliseconds 40 }
    }
    Send-Text $text
    if ($enter) { Start-Sleep -Milliseconds 80; Send-Keys 'enter' }
    $f
}
# Typing. Into a Citrix or remote-desktop window (-slow from the agent), a few characters at a time with a pause:
# the session passes keys on over the network and can drop them when they come in big batches.
$script:SlowType = $false
function Send-Text([string]$text) {
    if (-not $script:SlowType) { [OccNative]::Text($text); return }
    for ($i = 0; $i -lt $text.Length; $i += 6) { [OccNative]::Text($text.Substring($i, [math]::Min(6, $text.Length - $i))); Start-Sleep -Milliseconds 45 }
}
function Format-Target($t) {
    $bits = @()
    if ($t.type) { $bits += $t.type }
    if ($t.name) { $bits += "'$($t.name)'" } elseif ($t.text) { $bits += "text '$($t.text)'" } elseif ($t.aid) { $bits += "id $($t.aid)" }
    if ($t.window -and $t.window.title) { $bits += "in '$($t.window.title)'" }
    ($bits -join ' ')
}
$script:StopPath = $StopFile
$script:OwnEsc = Get-Date
function Test-Stop {
    if ($script:StopPath -and (Test-Path $script:StopPath)) { return $true }
    # Esc pressed by the person = stop now (the only key read while replaying).
    ((Get-Date) -gt $script:OwnEsc) -and (([OccNative]::GetAsyncKeyState(0x1B) -band 0x8000) -ne 0) -and $script:EscStops
}
$script:EscStops = $false

# A target as the recorder (and the agent) describe it: every way to find it again.
function New-Target($info, $win, [string]$crop) {
    $t = [ordered]@{}
    if ($win) { $wi = Get-WindowInfo $win; $t.window = [ordered]@{ title = $wi.title; process = $wi.process } }
    foreach ($k in 'name', 'type', 'aid') { if ($info.$k) { $t[$k] = $info.$k } }
    $wr = Get-WinRect $win
    if ($wr -and $wr.w -gt 0) { $c = Get-Center $info; $t.rel = [ordered]@{ fx = [math]::Round(($c[0] - $wr.x) / $wr.w, 4); fy = [math]::Round(($c[1] - $wr.y) / $wr.h, 4) } }
    if ($crop -and (Test-Path $crop)) { $t.image = $crop }
    if ($info.name -and $info.type -notin 'Edit', 'Document', 'ComboBox') { $t.text = $info.name }
    $t
}
# The nearest labelled thing to the left of / above a field ("To", "Subject"): its anchor.
function Add-Anchor($t, $info, $win) {
    if ($info.name -and $info.type -notin 'Edit', 'Document', 'ComboBox', 'Pane', 'Custom', 'Group') { return }
    $c = Get-Center $info; $best = $null; $bd = 1e9
    foreach ($e in Get-Elements $win 400) {
        if (-not $e.name -or $e.type -notin 'Text', 'Button', 'Hyperlink') { continue }
        $ec = Get-Center $e; $dx = $c[0] - $ec[0]; $dy = $c[1] - $ec[1]
        if ($dx -lt -20 -or $dy -lt -40) { continue }                            # labels sit left of or above their field
        # A label on the same row, to the left, is the field's own; one above it counts only if nothing is beside it.
        $sameRow = [math]::Abs($dy) -le [math]::Max(12, $info.h / 2) -and $dx -gt 0
        $d = if ($sameRow) { $dx / 3 } else { [math]::Abs($dx) / 2 + 3 * [math]::Abs($dy) }
        if ($d -lt $bd) { $bd = $d; $best = $e }
    }
    if ($best -and $bd -lt 400) { $ec = Get-Center $best; $t.anchor = [ordered]@{ name = $best.name; dx = $c[0] - $ec[0]; dy = $c[1] - $ec[1] } }
}
# What a box holds: an element (UI Automation patterns first) or an element's info (its window handle).
function Read-FieldText($el) {
    if (-not $el) { return $null }
    $h = 0
    if ($el -is [System.Windows.Automation.AutomationElement]) {
        $o = $null
        try { if ($el.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$o)) { return [string]$o.Current.Value } } catch { }
        try { if ($el.TryGetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern, [ref]$o)) { return [string]$o.DocumentRange.GetText(20000) } } catch { }
        $h = try { [int64]$el.Current.NativeWindowHandle } catch { 0 }
    } else { $h = [int64]$el.hwnd }
    if (-not $h) { return $null }
    # A classic box: MSAA's value, else the window text (never for a password box: MSAA hides those, and so do we)
    $m = [OccNative]::Msaa($h)
    if ($m -and $m[3] -eq '1') { return $null }
    if ($m -and $m[5] -eq '1') { return $m[2] }
    [OccNative]::WindowText($h)
}

# ---- the agent's interface: JSON lines --------------------------------------------------------------------------
function Invoke-Command1($req) {
    $a = $req.args
    switch ($req.cmd) {
        'ping' { return @{ pong = $true; ps = [string]$PSVersionTable.PSVersion } }
        'windows' { return @(Get-TopWindows | ForEach-Object { Get-WindowInfo $_ }) }
        'look' {
            $win = $AE::FromHandle([OccNative]::GetForegroundWindow())
            $note = ''
            if ($win -and $win.Current.Name -match 'Open Cruise Control') {
                # The kit's own page is in front (you just pressed Go): work with the window behind it instead.
                $behind = Get-TopWindows | Where-Object { $_.Current.Name -notmatch 'Open Cruise Control' -and $_.Current.ClassName -notin 'Shell_TrayWnd', 'Progman', 'WorkerW' } | Select-Object -First 1
                if ($behind) { $null = [OccNative]::Front([IntPtr][int64]$behind.Current.NativeWindowHandle); Start-Sleep -Milliseconds 300; $win = $behind; $note = "brought '$($behind.Current.Name)' to the front (the kit's own window was in front)" }
            }
            $els = @(Get-Elements $win 200)
            $wr = Get-WinRect $win
            if ($a.read -or $els.Count -lt 4) {
                try { $els += @(Read-Screen $wr | Select-Object -First 120 | ForEach-Object { $_.Remove('words'); $_ }); $note = (@($note, 'text read from the screen included') | Where-Object { $_ }) -join '; ' }
                catch { $note = (@($note, "can't read the screen: $($_.Exception.Message)") | Where-Object { $_ }) -join '; ' }
            }
            $n = 0; foreach ($e in $els) { $n++; $e.n = $n }
            $shot = ''
            if ($a.shot) { $shot = Save-Shot ([string]$a.shot) $wr $(if ($a.marks) { $els } else { $null }) }
            return @{ window = (Get-WindowInfo $win); rect = $wr; elements = $els; windows = @(Get-TopWindows | ForEach-Object { (Get-WindowInfo $_).title }); shot = $shot; note = $note }
        }
        'find' { $f = Find-Target $a.target ([double]$(if ($a.wait) { $a.wait } else { 5 })); if (-not $f) { throw "Not found: $(Format-Target $a.target)" }; return @{ el = $f.el; how = $f.how } }
        'click' {
            if ($a.target) { $f = Invoke-Click $a.target ([double]$(if ($a.wait) { $a.wait } else { 5 })) ([string]$(if ($a.button) { $a.button } else { 'left' })) ([int]$(if ($a.clicks) { $a.clicks } else { 1 })); return @{ how = $f.how; el = $f.el } }
            Invoke-Point $null ([int]$a.x) ([int]$a.y) ([string]$(if ($a.button) { $a.button } else { 'left' })) ([int]$(if ($a.clicks) { $a.clicks } else { 1 })); return @{ how = 'point' }
        }
        'type' {
            $script:SlowType = [bool]$a.slow
            if ($null -ne $a.x -and -not $a.target) {
                Invoke-Point $null ([int]$a.x) ([int]$a.y); Start-Sleep -Milliseconds 120
                if ($a.clear -ne $false) { Send-Keys 'ctrl+a'; Start-Sleep -Milliseconds 40 }
                Send-Text ([string]$a.text); if ($a.enter) { Start-Sleep -Milliseconds 80; Send-Keys 'enter' }
                return @{ how = 'point' }
            }
            $f = Invoke-Type $a.target ([string]$a.text) ([bool]$a.enter) ([bool]$(if ($null -ne $a.clear) { $a.clear } else { $true })) ([double]$(if ($a.wait) { $a.wait } else { 5 })); return @{ how = $(if ($f) { $f.how } else { 'cursor' }) } }
        'logins' {
            # the saved sign-ins the agent may ask for: names and places only, never a password
            if (-not (Test-LoginsAllowed)) { return @{ logins = @(); off = $true } }
            return @{ logins = @(Get-OccLogins | ForEach-Object { @{ name = $_.name; user = $_.user; where = @($_.where); ask = $_.ask } }) }
        }
        'browser_site' {
            # Is the window in front a browser, and on which site? For sign-ins the browser's own password manager fills.
            $fg = $AE::FromHandle([OccNative]::GetForegroundWindow())
            $proc = try { (Get-Process -Id $fg.Current.ProcessId -ErrorAction Stop).ProcessName.ToLower() } catch { '' }
            if ($Browsers -notcontains $proc) { return @{ browser = $false; app = $proc; title = [string]$fg.Current.Name } }
            $url = (Get-BrowserUrl $fg).Trim()
            $h = ($url -replace '^[a-z]+://', '' -replace '[/?#].*$', '' -replace ':\d+$', '').ToLower()
            return @{ browser = $true; app = $proc; host = $h; url = $url; secure = [bool]($h -and $url -notmatch '^http://') }
        }
        'type_login' {
            # Fill one field of a saved sign-in into the box at x,y. The value never leaves this process.
            if (-not (Test-LoginsAllowed)) { throw 'Filling in sign-ins is switched off by policy ("logins": false).' }
            $L = Get-OccLogin ([string]$a.name)
            if (-not $L) { throw "No saved sign-in is called '$($a.name)'. Saved: $((@(Get-OccLogins | ForEach-Object name)) -join ', ')" }
            $h = [OccNative]::GetForegroundWindow(); $fg = $AE::FromHandle($h)
            $place = Test-OccLoginPlace $L $fg
            if (-not $place.ok) { throw "Not filled in: $($place.why)." }
            $r = $fg.Current.BoundingRectangle
            if ([int]$a.x -lt $r.Left -or [int]$a.x -gt $r.Right -or [int]$a.y -lt $r.Top -or [int]$a.y -gt $r.Bottom) { throw 'Not filled in: that box is not in the window in front.' }
            $field = if ($a.field -eq 'password') { 'password' } else { 'user' }
            Invoke-Point $null ([int]$a.x) ([int]$a.y); Start-Sleep -Milliseconds 150
            if ([OccNative]::GetForegroundWindow() -ne $h) { throw 'Not filled in: another window came to the front.' }
            Send-Keys 'ctrl+a'; Start-Sleep -Milliseconds 40
            $v = if ($field -eq 'password') { [OccCred]::Secret("$LoginPrefix$($L.name)") } else { $L.user }
            if ([string]::IsNullOrEmpty($v)) { throw "The sign-in '$($L.name)' has no $field saved." }
            $how = $L.method
            try {
                if ($how -eq 'paste') {
                    $old = try { [System.Windows.Forms.Clipboard]::GetText() } catch { '' }
                    try { Set-ClipboardPrivate $v; Send-Keys 'ctrl+v'; Start-Sleep -Milliseconds 300 }
                    finally { try { if ($old) { [System.Windows.Forms.Clipboard]::SetText($old) } else { [System.Windows.Forms.Clipboard]::Clear() } } catch { } }
                } else { [OccNative]::Text($v) }
            } catch { $how = 'type'; [OccNative]::Text($v) }        # a clipboard that won't open: type it instead
            finally { $v = $null }
            if ($a.enter) { Start-Sleep -Milliseconds 80; Send-Keys 'enter' }
            return @{ ok = $true; field = $field; how = $how; place = $place.place }
        }
        'key' { Send-Keys ([string]$a.keys); return @{ ok = $true } }
        'focus' {
            # bring a window to the front by (part of) its title
            $want = ([string]$a.title).ToLower()
            $w = Get-TopWindows | Where-Object { $_.Current.Name.ToLower() -eq $want } | Select-Object -First 1
            if (-not $w) { $w = Get-TopWindows | Where-Object { $_.Current.Name.ToLower().Contains($want) } | Select-Object -First 1 }
            if (-not $w) { throw "No open window is called '$($a.title)'." }
            $ok = [OccNative]::Front([IntPtr][int64]$w.Current.NativeWindowHandle)
            return @{ title = $w.Current.Name; front = $ok }
        }
        'settle' {
            # Return as soon as the screen has changed and then stopped changing (or after max seconds).
            $max = if ($a.max) { [double]$a.max } else { 3 }; $quiet = if ($a.quiet) { [double]$a.quiet } else { 0.8 }
            $t0 = Get-Date; $last = [OccNative]::Thumb(); $changed = $false
            while (((Get-Date) - $t0).TotalSeconds -lt $max) {
                Start-Sleep -Milliseconds 250
                $cur = [OccNative]::Thumb(); $d = [OccNative]::Diff($cur, $last); $last = $cur
                if ($d -gt 1.5) { $changed = $true } elseif ($changed -or ((Get-Date) - $t0).TotalSeconds -gt $quiet) { break }
            }
            return @{ changed = $changed; secs = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1) }
        }
        'scroll' {
            $x = -1; $y = -1
            if ($a.target) { $f = Find-Target $a.target 3; if ($f) { $c = Get-Center $f.el; $x = $c[0]; $y = $c[1] } }
            [OccNative]::Wheel($x, $y, $(if ($a.dir -eq 'up') { 5 } else { -5 })); return @{ ok = $true }
        }
        'open' {
            $name = [string]$a.name
            # Folders and File Explorer: use a window that's already open instead of piling up new ones.
            if ($name -match '^\s*(file explorer|explorer(\.exe)?|this pc)\s*$') { $r = Use-ExplorerWindow ''; if ($r) { return $r } }
            elseif ($name -notmatch '^[a-z]+://' -and (Test-Path -LiteralPath $name -PathType Container)) {
                $r = Use-ExplorerWindow (Resolve-Path -LiteralPath $name).ProviderPath; if ($r) { return $r }
            }
            if ($name -match '^[a-z]+://' -or (Test-Path $name)) { Start-Process $name; return @{ how = 'started' } }
            $app = Get-StartApps | Where-Object { $_.Name -eq $name } | Select-Object -First 1
            if (-not $app) { $app = Get-StartApps | Where-Object { $_.Name -like "*$name*" } | Sort-Object { $_.Name.Length } | Select-Object -First 1 }
            if ($app) { Start-Process "shell:AppsFolder\$($app.AppID)"; return @{ how = "Start menu: $($app.Name)" } }
            Start-Process $name; return @{ how = 'started by name' }
        }
        'read' { return @(Read-Screen $(if ($a.rect) { $a.rect } else { Get-WinRect ($AE::FromHandle([OccNative]::GetForegroundWindow())) })) }
        'shot' { return @{ path = (Save-Shot ([string]$a.path) $a.rect $null) } }
        default { throw "Unknown command '$($req.cmd)'." }
    }
}
function Start-Server {
    [Console]::Out.WriteLine((ConvertTo-Json -Compress @{ ready = $true; ps = [string]$PSVersionTable.PSVersion }))
    while ($true) {
        $line = [Console]::In.ReadLine()
        if ($null -eq $line) { break }
        if (-not $line.Trim()) { continue }
        $req = $null
        try {
            $req = $line | ConvertFrom-Json
            $res = Invoke-Command1 $req
            $out = @{ id = $req.id; ok = $true; result = $res }
        } catch {
            $out = @{ id = $(if ($req) { $req.id } else { $null }); ok = $false; error = $_.Exception.Message }
        }
        [Console]::Out.WriteLine((ConvertTo-Json -Compress -Depth 8 $out))
        [Console]::Out.Flush()
    }
}

# ---- the recorder ---------------------------------------------------------------------------------------------
function Start-Recorder([string]$dir) {
    New-Item -ItemType Directory -Force $dir, (Join-Path $dir 'crops') | Out-Null
    $stop = Join-Path $dir 'stop'; Remove-Item $stop -ErrorAction SilentlyContinue
    $live = Join-Path $dir 'steps.jsonl'; [IO.File]::WriteAllText($live, '')
    $steps = New-Object System.Collections.Generic.List[object]
    $st = @{ lastT = [Environment]::TickCount; field = $null; lastClick = $null }   # field: the one you're in, and what it held when you got there
    $save = { [IO.File]::WriteAllText($live, (($steps | ForEach-Object { ConvertTo-Json -Compress -Depth 8 $_ }) -join "`n") + "`n") }
    $add = {
        param($s)
        $now = [Environment]::TickCount
        $s.gap = [math]::Round([math]::Max(0, ($now - $st.lastT)) / 1000, 1)
        $s.n = $steps.Count + 1
        $steps.Add($s)
        [IO.File]::AppendAllText($live, (ConvertTo-Json -Compress -Depth 8 $s) + "`n")
        $st.lastT = $now
    }
    $flush = {
        # What you typed is read from the field itself when you leave it: never from the keyboard.
        $f = $st.field
        if (-not $f) { return }
        $now = Read-FieldText $f.el
        if ($null -ne $now -and $now -ne $f.before) {
            $s = [ordered]@{ do = $(if ($f.secret) { 'type_secret' } else { 'type' }); target = $f.target; clear = $true }
            if (-not $f.secret) { $s.text = $now }
            # A click into the box just before is part of typing into it (replay clicks it anyway): one step, not two.
            $last = if ($steps.Count) { $steps[$steps.Count - 1] } else { $null }
            if ($last -and $last.do -eq 'click' -and -not $last.double -and $last.button -eq 'left' -and $last.target.type -eq $f.target.type -and
                $last.target.name -eq $f.target.name -and ([string]$last.target.window.title) -eq ([string]$f.target.window.title)) {
                $steps.RemoveAt($steps.Count - 1); $st.lastT = [Environment]::TickCount - [int](1000 * [double]$last.gap); & $save
            }
            & $add $s
        }
        $st.field = $null
    }
    [OccNative]::StartPolling((Join-Path $dir 'crops'))
    $ownPids = @($PID)
    try {
        while (-not (Test-Path $stop)) {
            $ev = $null
            while ([OccNative]::Events.TryDequeue([ref]$ev)) {
                $p = $ev -split '\|'
                if ($p[0] -eq 'click') {
                    $x = [int]$p[2]; $y = [int]$p[3]
                    $el = try { $AE::FromPoint((New-Object System.Windows.Point($x, $y))) } catch { $null }
                    if (-not $el) { continue }
                    $win = Get-TopWindow $el
                    $wt = try { [string]$win.Current.Name } catch { '' }
                    if ($wt -match 'Open Cruise Control' -or $ownPids -contains $el.Current.ProcessId) { continue }   # the kit's own page
                    & $flush
                    $info = Get-Info $el
                    $t = New-Target $info $win $p[5]
                    Add-Anchor $t $info $win
                    $last = if ($steps.Count) { $steps[$steps.Count - 1] } else { $null }
                    $lc = $st.lastClick; $st.lastClick = @{ t = [int]$p[4]; x = $x; y = $y }
                    if ($last -and $last.do -eq 'click' -and $p[1] -eq 'left' -and $lc -and ([int]$p[4] - $lc.t) -lt 500 -and
                        [math]::Abs($lc.x - $x) -lt 6 -and [math]::Abs($lc.y - $y) -lt 6 -and -not $last.double) {
                        $last.double = $true; & $save; continue                       # two quick clicks on one spot: a double-click
                    }
                    & $add ([ordered]@{ do = 'click'; button = $p[1]; target = $t; at = @($x, $y) })
                } elseif ($p[0] -eq 'key') {
                    $k = $p[1]
                    if ($k -in 'alt+tab', 'alt+shift+tab') { continue }               # switching windows: each step finds its own window
                    $inField = [bool]$st.field
                    $multi = $inField -and $st.field.target.type -eq 'Document'
                    # Editing keys inside a box are part of what ends up in it (recorded as text when you leave it).
                    if ($inField -and $k -match '^(ctrl\+[acvxzy]|delete|left|right|up|down|home|end|pageup|pagedown|shift\+(left|right|up|down|home|end)|ctrl\+(left|right|home|end))$') { continue }
                    if ($multi -and $k -in 'enter', 'tab', 'shift+enter') { continue }    # new lines and tabs in a document are text
                    if ($k -in 'tab', 'enter', 'shift+tab', 'esc') { & $flush }
                    $fw = try { $AE::FromHandle([OccNative]::GetForegroundWindow()) } catch { $null }
                    $wi = if ($fw) { $i0 = Get-WindowInfo $fw; [ordered]@{ title = $i0.title; process = $i0.process } } else { $null }
                    & $add ([ordered]@{ do = 'key'; keys = $k; window = $wi })
                }
            }
            # Which field has the cursor: remember what it held, so we can tell what you typed.
            $fe = try { $AE::FocusedElement } catch { $null }
            if ($fe) {
                $same = $st.field -and $(try { [System.Windows.Automation.Automation]::Compare($fe, $st.field.el) } catch { $false })
                if (-not $same) {
                    & $flush
                    $info = try { Get-Info $fe } catch { $null }
                    if ($info -and $info.type -in 'Edit', 'Document', 'ComboBox' -and $fe.Current.ProcessId -notin $ownPids) {
                        $win = Get-TopWindow $fe
                        if (-not ($(try { [string]$win.Current.Name } catch { '' }) -match 'Open Cruise Control')) {
                            $t = New-Target $info $win ''; Add-Anchor $t $info $win
                            $st.field = @{ el = $fe; before = (Read-FieldText $fe); target = $t; secret = [bool]$info.password }
                        }
                    }
                }
            }
            Start-Sleep -Milliseconds 100
        }
        & $flush
    } finally { [OccNative]::StopPolling() }
    # Pauses become waits: each step may wait up to 3x the time it took you (5-30 s) for its target to show up.
    $i = 0
    foreach ($s in $steps) { $i++; $s.n = $i; $s.wait = [math]::Min(30, [math]::Max(5, [math]::Round(3 * [double]$s.gap))) }
    & $save                                                                  # the review shows exactly what was kept
    $macro = [ordered]@{ version = 1; recorded = (Get-Date).ToString('s'); computer = $env:COMPUTERNAME; steps = $steps.ToArray() }
    [IO.File]::WriteAllText((Join-Path $dir 'macro.json'), (ConvertTo-Json -Depth 10 $macro), (New-Object Text.UTF8Encoding($false)))
    Write-Output "Recorded $($steps.Count) steps: $(Join-Path $dir 'macro.json')"
}

# ---- the runner -----------------------------------------------------------------------------------------------
function Expand-Text([string]$s, $vars) {
    if ($null -eq $s) { return '' }
    [regex]::Replace($s, '\{([A-Za-z_][\w ]*)\}', { param($m) $k = $m.Groups[1].Value; if ($vars.ContainsKey($k)) { [string]$vars[$k] } else { $m.Value } })
}
# A step's target with {values} filled in (a name like "Saved: {customer}"); the macro itself keeps the template.
function Expand-Target($t, $vars) {
    if (-not $t) { return $null }
    $c = $t | ConvertTo-Json -Depth 8 | ConvertFrom-Json
    foreach ($k in 'name', 'text') { if ($c.$k) { $c.$k = Expand-Text ([string]$c.$k) $vars } }
    if ($c.anchor -and $c.anchor.name) { $c.anchor.name = Expand-Text ([string]$c.anchor.name) $vars }
    if ($c.window -and $c.window.title) { $c.window.title = Expand-Text ([string]$c.window.title) $vars }
    $c
}
function Write-Event($o) { [Console]::Out.WriteLine((ConvertTo-Json -Compress -Depth 6 $o)); [Console]::Out.Flush() }
function Invoke-Macro([string]$path, $vars, [int]$from) {
    $macro = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json
    $base = Split-Path $path
    $steps = @($macro.steps)
    $healed = $false
    if (-not $vars.ContainsKey('oa')) { $vars['oa'] = $PSScriptRoot }          # the openadapt folder, for files that come with a task
    $script:EscStops = $true
    # for_each: the steps between it and "end" run once per row of a CSV file (its columns become {names})
    $i = [math]::Max(0, $from - 1)
    $loop = $null
    while ($i -lt $steps.Count) {
        if (Test-Stop) { Write-Event @{ status = 'stopped'; step = $i + 1 }; return 2 }
        $s = $steps[$i]
        if ($s.target -and $s.target.image -and -not [IO.Path]::IsPathRooted([string]$s.target.image)) { $s.target.image = Join-Path $base $s.target.image }
        $n = $i + 1
        $wait = if ($s.wait) { [double]$s.wait } else { 8 }
        $tg = Expand-Target $s.target $vars
        if ($s.do -eq 'for_each') {
            # the steps between here and "end" run once per row of a CSV file; its column names become {names}
            $file = Expand-Text ([string]$s.list) $vars
            $rows = @(try { Import-Csv $file -ErrorAction Stop } catch { Write-Event @{ step = $n; status = 'fail'; error = "Can't read the list '$file': $($_.Exception.Message)"; do = 'for_each' }; return 4 })
            $stop = $i + 1; while ($stop -lt $steps.Count -and $steps[$stop].do -ne 'end') { $stop++ }
            if (-not $rows.Count) { Write-Event @{ step = $n; status = 'ok'; did = "the list $file is empty: skipped" }; $i = $stop + 1; continue }
            $loop = @{ start = $i + 1; rows = $rows; k = 0 }
            foreach ($p in $rows[0].PSObject.Properties) { $vars[$p.Name] = [string]$p.Value }
            Write-Event @{ step = $n; status = 'ok'; did = "row 1 of $($rows.Count) from $file" }
            $i++; continue
        }
        if ($s.do -eq 'end') {
            if ($loop -and ++$loop.k -lt $loop.rows.Count) {
                foreach ($p in $loop.rows[$loop.k].PSObject.Properties) { $vars[$p.Name] = [string]$p.Value }
                Write-Event @{ step = $n; status = 'ok'; did = "row $($loop.k + 1) of $($loop.rows.Count)" }
                $i = $loop.start; continue
            }
            $loop = $null; $i++; continue
        }
        try {
            switch ($s.do) {
                'click' { $f = Invoke-Click $tg $wait ([string]$(if ($s.button) { $s.button } else { 'left' })) $(if ($s.double) { 2 } else { 1 }) }
                'type' { $f = Invoke-Type $tg (Expand-Text ([string]$s.text) $vars) ([bool]$s.enter) ($s.clear -ne $false) $wait }
                'type_secret' { Write-Event @{ step = $n; status = 'needs_you'; did = "a password or code goes into $(Format-Target $tg): type it yourself" }; return 5 }
                'key' {
                    if ($s.window) { $w = Find-Window $s.window; if ($w) { $null = [OccNative]::Front([IntPtr][int64]$w.Current.NativeWindowHandle) } }
                    Send-Keys ([string]$s.keys); $f = $null
                }
                'wait_for' { $f = Find-Target $tg $wait; if (-not $f) { throw "Waited $wait s for $(Format-Target $tg)." } }
                'wait_gone' {
                    # e.g. a "Sending..." box or a progress bar: wait until it has gone
                    $deadline = (Get-Date).AddSeconds($wait); $f = $null
                    while ((Get-Date) -lt $deadline) { $w = Find-Window $tg.window; if (-not $w -or -not (Find-Quick $tg $w)) { break }; Start-Sleep -Milliseconds 300 }
                    if ((Get-Date) -ge $deadline) { throw "$(Format-Target $tg) was still there after $wait s." }
                }
                'wait' { Start-Sleep -Seconds ([double]$s.secs); $f = $null }
                'open' { $null = Invoke-Command1 @{ cmd = 'open'; args = @{ name = (Expand-Text ([string]$s.name) $vars) } }; $f = $null }
                default { throw "Unknown step '$($s.do)'." }
            }
            $did = switch ($s.do) { 'type' { "type '$(Expand-Text ([string]$s.text) $vars)' into $(Format-Target $tg)" } 'key' { "press $($s.keys)" }
                                    'open' { "open $(Expand-Text ([string]$s.name) $vars)" } 'wait' { "wait $($s.secs) s" } default { "$($s.do) $(Format-Target $tg)" } }
            $ev = [ordered]@{ step = $n; status = 'ok'; did = $did }
            if ($f -and $f.how -notin 'id', 'name' -and ([string]$s.target.name) -notmatch '\{') {
                # Healed: found another way. Write down what found it, so the next run starts there.
                $ev.status = 'healed'; $ev.how = $f.how
                if ($f.el.name -and $f.el.type -notin 'ScreenText', 'Picture', 'Position') {
                    $s.target | Add-Member -NotePropertyName name -NotePropertyValue $f.el.name -Force
                    $s.target | Add-Member -NotePropertyName type -NotePropertyValue $f.el.type -Force
                    if ($f.el.aid) { $s.target | Add-Member -NotePropertyName aid -NotePropertyValue $f.el.aid -Force }
                    $healed = $true
                }
            }
            Write-Event $ev
            Start-Sleep -Milliseconds 150
        } catch {
            Write-Event @{ step = $n; status = 'fail'; error = $_.Exception.Message; do = $s.do; target = $(if ($tg) { Format-Target $tg } else { '' }) }
            if ($healed) { Save-Macro $macro $path }
            return 4
        }
        $i++
    }
    if ($healed) { Save-Macro $macro $path; Write-Event @{ status = 'saved'; did = 'updated the macro with what found the healed steps' } }
    Write-Event @{ status = 'done' }
    0
}
function Save-Macro($macro, [string]$path) {
    $base = Split-Path $path
    foreach ($s in @($macro.steps)) { if ($s.target -and $s.target.image) { $s.target.image = ([string]$s.target.image).Replace("$base\", '') } }
    [IO.File]::WriteAllText($path, (ConvertTo-Json -Depth 10 $macro), (New-Object Text.UTF8Encoding($false)))
}

# ---- self-test: a window of its own (never your programs), driven like a person would ----------------------------
$TestForm = @'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
$f = New-Object System.Windows.Forms.Form
$f.Text = 'OCC Self-Test'; $f.Width = 560; $f.Height = 330; $f.StartPosition = 'CenterScreen'; $f.TopMost = $true
$big = New-Object System.Windows.Forms.Label; $big.Text = 'Cruise Control reads this'; $big.Font = New-Object System.Drawing.Font('Segoe UI', 18)
$big.AutoSize = $true; $big.Left = 20; $big.Top = 12; $f.Controls.Add($big)
$l1 = New-Object System.Windows.Forms.Label; $l1.Text = 'To'; $l1.Left = 20; $l1.Top = 74; $l1.Width = 40; $f.Controls.Add($l1)
$to = New-Object System.Windows.Forms.TextBox; $to.Left = 70; $to.Top = 70; $to.Width = 300; $f.Controls.Add($to)
$l2 = New-Object System.Windows.Forms.Label; $l2.Text = 'Message'; $l2.Left = 20; $l2.Top = 114; $l2.Width = 50; $f.Controls.Add($l2)
$msg = New-Object System.Windows.Forms.TextBox; $msg.Left = 70; $msg.Top = 110; $msg.Width = 300; $msg.AccessibleName = 'Message'; $f.Controls.Add($msg)
$save = New-Object System.Windows.Forms.Button; $save.Text = 'Save'; $save.Left = 70; $save.Top = 150; $save.Visible = $false; $f.Controls.Add($save)
$st = New-Object System.Windows.Forms.Label; $st.Left = 70; $st.Top = 195; $st.Width = 440; $st.Height = 40; $st.Font = New-Object System.Drawing.Font('Segoe UI', 12); $f.Controls.Add($st)
$save.Add_Click({ $st.Text = "Saved: $($to.Text) / $($msg.Text)" })
$t = New-Object System.Windows.Forms.Timer; $t.Interval = 1500; $t.Add_Tick({ $save.Visible = $true; $t.Stop() })   # a button that shows up late
$f.Add_Shown({ $t.Start(); $f.Activate() })
[void]$f.ShowDialog()
'@
function Invoke-SelfTest {
    $results = New-Object System.Collections.Generic.List[object]
    function Check([string]$what, [scriptblock]$do) {
        $t0 = Get-Date
        try { $d = & $do; $results.Add([pscustomobject]@{ Check = $what; Result = 'PASS'; Detail = [string]$d; Secs = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1) }) }
        catch { $results.Add([pscustomobject]@{ Check = $what; Result = 'FAIL'; Detail = $_.Exception.Message; Secs = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1) }) }
        Write-Host ("  {0,-4} {1}" -f $results[-1].Result, $what) -ForegroundColor $(if ($results[-1].Result -eq 'PASS') { 'Green' } else { 'Yellow' })
    }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "occ-selftest-$PID"; New-Item -ItemType Directory -Force $tmp | Out-Null
    $clip = try { Get-Clipboard -Raw } catch { $null }
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $W = @{ title = 'OCC Self-Test' }
    $script:form = $null; $script:w = $null; $script:ocrHit = $null
    function Open-Form {
        $ff = Join-Path $tmp 'form.ps1'; [IO.File]::WriteAllText($ff, $TestForm)
        $script:form = Start-Process $ps -ArgumentList "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ff`"" -PassThru
        $deadline = (Get-Date).AddSeconds(20)
        do { Start-Sleep -Milliseconds 300; $script:w = Find-Window $W } while (-not ($script:w -and $script:w.Current.Name -eq 'OCC Self-Test') -and (Get-Date) -lt $deadline)
        if (-not ($script:w -and $script:w.Current.Name -eq 'OCC Self-Test')) { throw 'the test window did not appear' }
    }
    function Close-Form { if ($script:form -and -not $script:form.HasExited) { Stop-Process -Id $script:form.Id -Force -ErrorAction SilentlyContinue }; Start-Sleep -Milliseconds 300 }
    Write-Host "`nChecking that this PC can be seen and used with Windows' own tools. A small test window opens; please don't touch the mouse for about 30 seconds.`n" -ForegroundColor Cyan
    try {
        Check 'Windows PowerShell 5.1 (needed for reading the screen)' { if ($PSVersionTable.PSEdition -ne 'Desktop') { throw "this is PowerShell $($PSVersionTable.PSVersion); run it with powershell.exe" }; "PowerShell $($PSVersionTable.PSVersion)" }
        Check 'Open a test window and find it (UI Automation)' { Open-Form; "'$($script:w.Current.Name)', process $((Get-WindowInfo $script:w).process)" }
        Check 'List its controls' { $e = @(Get-Elements $script:w 100); if ($e.Count -lt 4) { throw "only $($e.Count): $(($e | ForEach-Object { "$($_.type) '$($_.name)'" }) -join ', ')" }; "$($e.Count): " + (($e | Select-Object -First 6 | ForEach-Object { "$($_.type) '$($_.name)'" }) -join ', ') }
        Check 'Type into a box found by its name (mouse + keys)' {
            $null = Invoke-Type @{ window = $W; type = 'Edit'; name = 'Message' } 'hello from the self-test' $false $true 5
            Start-Sleep -Milliseconds 300
            $f = Find-Target @{ window = $W; type = 'Edit'; name = 'Message' } 3
            $txt = Read-FieldText $f.el; if ($txt -ne 'hello from the self-test') { throw "the box holds '$txt'" }; 'typed and read back'
        }
        Check 'Shortcut keys (select all, copy)' { Send-Keys 'ctrl+a'; Send-Keys 'ctrl+c'; Start-Sleep -Milliseconds 400; $c = Get-Clipboard -Raw; if ($c -notmatch 'self-test') { throw "clipboard has '$c'" }; 'ctrl+a, ctrl+c' }
        Check 'Find a box by the label next to it' {
            $f = Find-Target @{ window = $W; type = 'Edit'; anchor = @{ name = 'To'; dx = 200; dy = 0 } } 3
            if (-not $f) { throw 'not found' }; "found by: $($f.how)"
        }
        Check 'Screenshot with numbered marks' {
            $p = Join-Path $tmp 'marks.png'; $k = 0
            $null = Save-Shot $p (Get-WinRect $script:w) @(Get-Elements $script:w 50 | ForEach-Object { $k++; $_.n = $k; $_ })
            "$p ($([math]::Round((Get-Item $p).Length / 1KB)) KB)"
        }
        Check 'Read text off the screen (Windows OCR)' {
            $l = @(Read-Screen (Get-WinRect $script:w)); $hit = $l | Where-Object { $_.name -match 'reads this' } | Select-Object -First 1
            if (-not $hit) { throw "$($l.Count) lines read, none with 'reads this': $((($l | Select-Object -First 5).name) -join ' | ')" }
            $script:ocrHit = $hit   # the next check uses this line; reading again could miss it (OCR differs run to run)
            "'$($hit.name)' at $($hit.x),$($hit.y)"
        }
        Check 'Find by picture' {
            $l = $script:ocrHit
            if (-not $l) { throw 'needs the OCR check to pass first' }
            $crop = Join-Path $tmp 'crop.png'
            $bm = [OccNative]::Grab($l.x - 4, $l.y - 4, $l.w + 8, $l.h + 8); $bm.Save($crop); $bm.Dispose()
            $wr = Get-WinRect $script:w; $r = [OccNative]::FindImage($crop, $wr.x, $wr.y, $wr.w, $wr.h) -split ','
            if ([math]::Abs([int]$r[0] - ($l.x + $l.w / 2)) -gt 8 -or [math]::Abs([int]$r[1] - ($l.y + $l.h / 2)) -gt 8) { throw "found at $($r[0]),$($r[1]); it is at $($l.x + $l.w / 2),$($l.y + $l.h / 2)" }
            "within a few pixels (difference $($r[2]))"
        }
        Check 'Replay a macro: a value, a late button, a check' {
            Close-Form; Open-Form
            $m = Join-Path $tmp 'macro.json'
            $macro = @{ version = 1; steps = @(
                @{ do = 'type'; text = '{who}'; target = @{ window = $W; type = 'Edit'; anchor = @{ name = 'To'; dx = 200; dy = 0 } }; wait = 5 },
                @{ do = 'type'; text = 'weekly quote'; target = @{ window = $W; type = 'Edit'; name = 'Message' }; wait = 5 },
                @{ do = 'click'; target = @{ window = $W; type = 'Button'; name = 'Save' }; wait = 8 },
                @{ do = 'wait_for'; target = @{ window = $W; name = 'Saved: {who} / weekly quote' }; wait = 5 }) }
            [IO.File]::WriteAllText($m, (ConvertTo-Json -Depth 8 $macro))
            $out = [IO.StringWriter]::new(); $old = [Console]::Out; [Console]::SetOut($out)
            try { $code = Invoke-Macro $m @{ who = 'amy@example.com' } 1 } finally { [Console]::SetOut($old) }
            if ($code -ne 0) { throw "stopped (exit $code): $(($out.ToString() -split "`n" | Where-Object { $_ -match 'fail' }) -join ' ')" }
            'typed, waited for the Save button, clicked it, saw "Saved"'
        }
        Check 'Record: clicks, and what a box holds when you leave it' {
            Close-Form; Open-Form
            $rd = Join-Path $tmp 'rec'
            New-Item -ItemType Directory -Force $rd | Out-Null                      # own the folder first, so the stop signal below can't race the recorder's own mkdir on a slow start
            $rec = Start-Process $ps -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`" -Record -Out `"$rd`"" -PassThru
            Start-Sleep -Seconds 3                                                  # the recorder starting up
            $to = (Find-Target @{ window = $W; type = 'Edit'; anchor = @{ name = 'To'; dx = 200; dy = 0 } } 3).el; $c = Get-Center $to
            [OccNative]::Click($c[0], $c[1], 'left', 1); Start-Sleep -Milliseconds 500
            [OccNative]::Text('bob@example.com'); Start-Sleep -Milliseconds 500
            $sv = (Find-Target @{ window = $W; type = 'Button'; name = 'Save' } 5).el; $c = Get-Center $sv
            [OccNative]::Click($c[0], $c[1], 'left', 1); Start-Sleep -Milliseconds 800
            [IO.File]::WriteAllText((Join-Path $rd 'stop'), 'stop')
            $deadline = (Get-Date).AddSeconds(15); while (-not (Test-Path (Join-Path $rd 'macro.json')) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 300 }
            if (-not (Test-Path (Join-Path $rd 'macro.json'))) { if (-not $rec.HasExited) { Stop-Process -Id $rec.Id -Force }; throw "the recorder wrote nothing: $((Get-Content (Join-Path $rd 'record.err') -Raw -ErrorAction SilentlyContinue))" }
            $steps = @((Get-Content (Join-Path $rd 'macro.json') -Raw | ConvertFrom-Json).steps)
            $typed = $steps | Where-Object { $_.do -eq 'type' -and $_.text -eq 'bob@example.com' }
            $click = $steps | Where-Object { $_.do -eq 'click' -and $_.target.name -eq 'Save' }
            if (-not $typed -or -not $click) { throw "recorded: $(($steps | ForEach-Object { "$($_.do) $($_.target.name) $($_.text)" }) -join '; ')" }
            "$($steps.Count) steps: type 'bob@example.com' (found by $(if ($typed.target.anchor) { "its label '$($typed.target.anchor.name)'" } else { 'name' })), click Save"
        }
    } finally {
        Close-Form
        if ($null -ne $clip) { try { Set-Clipboard -Value $clip } catch { } }
    }
    $results | Format-Table -AutoSize -Wrap | Out-String -Width 220 | Write-Host
    $bad = @($results | Where-Object Result -eq 'FAIL').Count
    Write-Host $(if ($bad) { "$bad check(s) failed. Copy everything above into the chat (the files are in $tmp)." } else { "All checks passed: this PC can be seen and used with nothing but Windows itself." }) -ForegroundColor $(if ($bad) { 'Yellow' } else { 'Green' })
}

# ---- entry ------------------------------------------------------------------------------------------------------
if ($Serve) { Start-Server; exit 0 }
if ($Record) { if (-not $Out) { throw 'Give -Out <folder>.' }; Start-Recorder $Out; exit 0 }
if ($RunMacro) {
    $vars = @{}
    if ($Params) { $p = if (Test-Path $Params) { Get-Content $Params -Raw | ConvertFrom-Json } else { $Params | ConvertFrom-Json }; foreach ($x in $p.PSObject.Properties) { $vars[$x.Name] = [string]$x.Value } }
    exit (Invoke-Macro $RunMacro $vars $From)
}
if ($SelfTest) { Invoke-SelfTest; exit 0 }
Get-Help $PSCommandPath
