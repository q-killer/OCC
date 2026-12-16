<#
  logins.ps1 - saved sign-ins the agent may fill in, kept in Windows Credential Manager (encrypted for your Windows account).
    tools\logins.bat                      add, list, test or remove sign-ins (or: logins.ps1 -Add / -List / -Remove <name>)
  Each sign-in has a name ("intuit"), where it may be used (web sites by domain: intuit.com; programs by name:
  app:TurboTax), the user name and the password, and how it is entered: typed (default) or pasted. When the agent
  meets a sign-in box it asks for the sign-in by name and hands.ps1 fills it in: the password never goes to the model,
  the run's log or the step list, and it is refused in any window or site you didn't list for it (in a browser the
  address bar's domain is checked, not the page title, so a look-alike page doesn't get it). Pasted values are kept
  out of clipboard history and cloud clipboard, and the clipboard is put back afterwards.
  One-time codes (text message, authenticator) are never saved: those stay with you.
  Policy: "logins": false in policy.json switches filling sign-ins off.
#>
param([switch]$Add, [switch]$List, [string]$Remove = '', [string]$Test = '')

if (-not ('OccCred' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class OccCred {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct CREDENTIAL {
        public int Flags; public int Type; public string TargetName; public string Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public int CredentialBlobSize; public IntPtr CredentialBlob; public int Persist;
        public int AttributeCount; public IntPtr Attributes; public string TargetAlias; public string UserName;
    }
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredWriteW(ref CREDENTIAL c, int flags);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredReadW(string target, int type, int flags, out IntPtr c);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredDeleteW(string target, int type, int flags);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredEnumerateW(string filter, int flags, out int count, out IntPtr creds);
    [DllImport("advapi32.dll")] static extern void CredFree(IntPtr p);

    public static void Write(string target, string user, string secret, string comment) {
        CREDENTIAL c = new CREDENTIAL();
        c.Type = 1; c.Persist = 2; c.TargetName = target; c.UserName = user; c.Comment = comment;   // generic, this PC only
        byte[] b = System.Text.Encoding.Unicode.GetBytes(secret ?? "");
        c.CredentialBlobSize = b.Length; c.CredentialBlob = Marshal.AllocHGlobal(Math.Max(1, b.Length));
        Marshal.Copy(b, 0, c.CredentialBlob, b.Length);
        try { if (!CredWriteW(ref c, 0)) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error()); }
        finally { for (int i = 0; i < b.Length; i++) Marshal.WriteByte(c.CredentialBlob, i, 0); Marshal.FreeHGlobal(c.CredentialBlob); Array.Clear(b, 0, b.Length); }
    }
    // target <tab> user name <tab> comment, for every credential matching the filter. Never the secret.
    public static string[] List(string filter) {
        int n; IntPtr p; List<string> r = new List<string>();
        if (!CredEnumerateW(filter, 0, out n, out p)) return r.ToArray();
        try {
            for (int i = 0; i < n; i++) {
                CREDENTIAL c = (CREDENTIAL)Marshal.PtrToStructure(Marshal.ReadIntPtr(p, i * IntPtr.Size), typeof(CREDENTIAL));
                r.Add(c.TargetName + "\t" + (c.UserName ?? "") + "\t" + (c.Comment ?? ""));
            }
        } finally { CredFree(p); }
        return r.ToArray();
    }
    public static string Secret(string target) {
        IntPtr p;
        if (!CredReadW(target, 1, 0, out p)) return null;
        try {
            CREDENTIAL c = (CREDENTIAL)Marshal.PtrToStructure(p, typeof(CREDENTIAL));
            return c.CredentialBlobSize > 0 ? Marshal.PtrToStringUni(c.CredentialBlob, c.CredentialBlobSize / 2) : "";
        } finally { CredFree(p); }
    }
    public static bool Delete(string target) { return CredDeleteW(target, 1, 0); }
}
'@
}

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$LoginPrefix = 'OCC:login:'
$Browsers = 'chrome', 'msedge', 'firefox', 'brave', 'opera', 'vivaldi', 'iexplore'

function Test-LoginsAllowed {
    # policy.json (machine-wide or in openadapt\) "logins": false switches this off
    $files = @((Join-Path $env:ProgramData 'OCC\policy.json'), (Join-Path $PSScriptRoot 'policy.json')) | Where-Object { Test-Path $_ }
    foreach ($f in $files) { try { $j = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json; if ($j.PSObject.Properties['logins'] -and -not $j.logins) { return $false } } catch { } }
    $true
}

function Get-OccLogins {
    # name, user, where[], method, ask. No passwords.
    foreach ($l in [OccCred]::List("$LoginPrefix*")) {
        $p = $l -split "`t", 3
        $m = try { $p[2] | ConvertFrom-Json } catch { $null }
        $w = if ($m) { @($m.where) } else { @() }
        [pscustomobject]@{
            name   = $p[0].Substring($LoginPrefix.Length)
            user   = $p[1]
            where  = @($w | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
            method = $(if ($m -and $m.method -eq 'paste') { 'paste' } else { 'type' })
            ask    = [bool]($m -and $m.ask)
        }
    }
}
function Get-OccLogin([string]$Name) { Get-OccLogins | Where-Object { $_.name -eq $Name.Trim() } | Select-Object -First 1 }

function Save-OccLogin([string]$Name, [string[]]$Where, [string]$User, [Security.SecureString]$Password, [string]$Method = 'type', [bool]$Ask = $false) {
    if ($Name -notmatch '^[\w.-]{1,40}$') { throw 'A name is 1-40 letters, digits, dots, dashes or underscores (e.g. intuit).' }
    $Where = @($Where | ForEach-Object { $_.Trim().ToLower() -replace '^https?://', '' -replace '/.*$', '' -replace '^www\.', '' } | Where-Object { $_ })
    if (-not $Where) { throw 'Say where it may be used: a web site (intuit.com) or a program (app:TurboTax).' }
    $comment = [ordered]@{ where = $Where; method = $(if ($Method -eq 'paste') { 'paste' } else { 'type' }); ask = $Ask } | ConvertTo-Json -Compress
    if ($comment.Length -gt 250) { throw 'Too many places listed (keep it under about 200 characters).' }
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)
    try { [OccCred]::Write("$LoginPrefix$Name", $User, [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b), $comment) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}

function Get-BrowserUrl($win) {
    # The address bar's text (Chrome, Edge, Brave, Firefox): what the page really is, not what its title says.
    $AEl = [System.Windows.Automation.AutomationElement]
    $cond = New-Object System.Windows.Automation.PropertyCondition($AEl::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit)
    foreach ($e in $win.FindAll([System.Windows.Automation.TreeScope]::Descendants, $cond)) {
        if ($e.Current.Name -match 'address|search or enter|search with') {
            $vp = $null
            if ($e.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) { return [string]$vp.Current.Value }
        }
    }
    ''
}

function Get-BrowserPage($win) {
    # The tab in front's page, not the whole window: Chrome and Edge keep every open tab's page in the window's
    # accessibility tree, all reported on screen and full size, so reading the window read old tabs first (seen
    # 2026-12-16: a search for an airline's rules came back as yesterday's Skiplagged results and driver ads, 2276
    # lines of them, from 17 tabs earlier runs had left open). Each page reports its own address: the tab in front's
    # is the one the address bar shows (several: the lowest on screen; background tabs report a page at the top).
    # None matches: the page lowest on screen. None at all: the window.
    $AEl = [System.Windows.Automation.AutomationElement]
    $cond = New-Object System.Windows.Automation.PropertyCondition($AEl::ControlTypeProperty, [System.Windows.Automation.ControlType]::Document)
    $norm = { param($u) ([string]$u).Trim().ToLower() -replace '^[a-z][a-z0-9+.-]*://', '' -replace '^www\.', '' -replace '#.*$', '' -replace '/+$', '' }
    $bar = & $norm (Get-BrowserUrl $win)
    $docs = @(foreach ($d in $win.FindAll([System.Windows.Automation.TreeScope]::Descendants, $cond)) {
        try {
            $r = $d.Current.BoundingRectangle
            if ($r.IsEmpty -or $r.Width -lt 100 -or $r.Height -lt 100) { continue }
            $vp = $null; $v = ''
            if ($d.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) { $v = [string]$vp.Current.Value }
            [pscustomobject]@{ el = $d; url = (& $norm $v); y = $r.Y }
        } catch { }
    })
    if (-not $docs) { return $win }
    $hit = @($docs | Where-Object { $bar -and $_.url -eq $bar })
    if (-not $hit) { $hit = @($docs | Where-Object { $bar -and $_.url -and ($_.url.StartsWith($bar) -or $bar.StartsWith($_.url)) }) }
    if (-not $hit) { $hit = $docs }
    ($hit | Sort-Object y -Descending | Select-Object -First 1).el
}

function Close-BrowserTab($win, [string]$Title) {
    # Closes the tab whose title starts with $Title through the tab strip's own Close button (UI Automation), so it
    # works while the browser isn't the window in front (a run in the background). $true if it found and pressed it.
    if (-not $Title) { return $false }
    $AEl = [System.Windows.Automation.AutomationElement]
    $tabs = $win.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition($AEl::ControlTypeProperty, [System.Windows.Automation.ControlType]::TabItem)))
    foreach ($t in $tabs) {
        if (-not ([string]$t.Current.Name).StartsWith($Title)) { continue }
        $btns = $t.FindAll([System.Windows.Automation.TreeScope]::Descendants,
            (New-Object System.Windows.Automation.PropertyCondition($AEl::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)))
        foreach ($b in $btns) {
            if ([string]$b.Current.Name -notmatch '^Close') { continue }
            $ip = $null
            if ($b.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$ip)) { $ip.Invoke(); return $true }
        }
    }
    $false
}

function Test-OccLoginPlace($Login, $win) {
    # Is the window in front one of the places this sign-in may be used? @{ ok; place; why }
    $proc = try { (Get-Process -Id $win.Current.ProcessId -ErrorAction Stop).ProcessName.ToLower() } catch { '' }
    $title = [string]$win.Current.Name
    if ($Browsers -contains $proc) {
        $url = (Get-BrowserUrl $win).Trim()
        if (-not $url) { return @{ ok = $false; why = "can't read the browser's address bar, so it can't tell which site this is" } }
        if ($url -match '^http://') { return @{ ok = $false; why = "the page isn't secure (http://)" } }
        $h = ($url -replace '^[a-z]+://', '' -replace '[/?#].*$', '' -replace ':\d+$', '').ToLower()
        foreach ($w in $Login.where | Where-Object { $_ -notlike 'app:*' }) {
            if ($h -eq $w -or $h.EndsWith(".$w")) { return @{ ok = $true; place = $h } }
        }
        return @{ ok = $false; why = "this page is $h, and the sign-in '$($Login.name)' is only for $(($Login.where) -join ', ')" }
    }
    foreach ($w in $Login.where | Where-Object { $_ -like 'app:*' }) {
        $a = $w.Substring(4).Trim().ToLower()
        if ($a -and ($proc -eq $a -or $title.ToLower().Contains($a))) { return @{ ok = $true; place = "$proc ($title)" } }
    }
    @{ ok = $false; why = "the window in front is '$title' ($proc), and the sign-in '$($Login.name)' is only for $(($Login.where) -join ', ')" }
}

function Set-ClipboardPrivate([string]$Text) {
    # Clipboard text kept out of Win+V history and the cloud clipboard.
    Add-Type -AssemblyName System.Windows.Forms
    $d = New-Object System.Windows.Forms.DataObject
    $d.SetData([System.Windows.Forms.DataFormats]::UnicodeText, $Text)
    foreach ($f in 'ExcludeClipboardContentFromMonitorProcessing', 'CanIncludeInClipboardHistory', 'CanUploadToCloudClipboard') {
        $d.SetData($f, (New-Object IO.MemoryStream(, [byte[]](0, 0, 0, 0))))
    }
    [System.Windows.Forms.Clipboard]::SetDataObject($d, $false, 5, 100)
}

# ---- tools\logins.bat ----------------------------------------------------------------------------------------
function Show-Logins {
    $all = @(Get-OccLogins)
    if (-not $all) { Write-Host 'No saved sign-ins yet.'; return }
    foreach ($l in $all) { Write-Host ("  {0,-16} {1,-30} {2}  ({3}{4})" -f $l.name, $l.user, ($l.where -join ', '), $l.method, $(if ($l.ask) { ', asks first' } else { '' })) }
}
function Read-NewLogin {
    Write-Host 'A new sign-in for OCC. It is kept in Windows Credential Manager for your Windows account only.' -ForegroundColor Cyan
    $name = (Read-Host 'Short name (e.g. intuit, fieldnation)').Trim()
    Write-Host 'Where may it be used? Web sites by domain (intuit.com covers its subdomains), programs as app:<name>'
    Write-Host '(e.g. app:TurboTax). Separate several with commas.'
    $where = (Read-Host 'Where') -split '[,;]'
    $user = Read-Host 'User name or email'
    $p1 = Read-Host 'Password' -AsSecureString; $p2 = Read-Host 'Password again' -AsSecureString
    $eq = { param($a, $b)
        $x = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($a); $y = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($b)
        try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($x) -ceq [Runtime.InteropServices.Marshal]::PtrToStringBSTR($y) }
        finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($x); [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($y) } }
    if (-not (& $eq $p1 $p2)) { throw "The two passwords don't match. Nothing was saved." }
    $method = if ((Read-Host 'Enter it by typing (T) or pasting (P)? [T]') -match '^\s*p') { 'paste' } else { 'type' }
    $ask = (Read-Host 'Ask you each time before it fills it in? (y/N)') -match '^\s*y'
    Save-OccLogin $name $where $user $p1 $method $ask
    Write-Host "Saved '$name'." -ForegroundColor Green
}

if ($MyInvocation.InvocationName -ne '.') {
    $ErrorActionPreference = 'Stop'
    try {
        if ($Add) { Read-NewLogin }
        elseif ($List) { Show-Logins }
        elseif ($Remove) { if ([OccCred]::Delete("$LoginPrefix$Remove")) { Write-Host "Removed '$Remove'." } else { Write-Host "No saved sign-in is called '$Remove'." } }
        elseif ($Test) {        # for checking only: a saved sign-in's details and whether a password is there, never the password
            $l = Get-OccLogin $Test; if (-not $l) { Write-Host "No saved sign-in is called '$Test'."; exit 1 }
            $s = [OccCred]::Secret("$LoginPrefix$Test")
            Write-Host "$($l.name): user $($l.user); where $($l.where -join ', '); $($l.method); password saved: $([bool]$s) ($($s.Length) characters)"
        }
        else {
            if (-not (Test-LoginsAllowed)) { Write-Host 'Note: policy.json has "logins": false, so the agent will not fill these in.' -ForegroundColor Yellow }
            while ($true) {
                Write-Host ''; Write-Host 'Saved sign-ins:' -ForegroundColor Cyan; Show-Logins
                $c = (Read-Host "`n[A]dd, [R]emove, or Enter to finish").Trim()
                if (-not $c) { break }
                try {
                    if ($c -match '^a') { Read-NewLogin }
                    elseif ($c -match '^r') { $n = (Read-Host 'Name to remove').Trim(); if ([OccCred]::Delete("$LoginPrefix$n")) { Write-Host "Removed '$n'." } else { Write-Host "No sign-in is called '$n'." } }
                } catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
            }
        }
    } catch { Write-Host $_.Exception.Message -ForegroundColor Yellow; exit 1 }
}
