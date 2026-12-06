<#
  audit-signatures.ps1 - which programs and scripts on the stick are signed, and by whom. Read-only.
    powershell -ExecutionPolicy Bypass -File tools\audit-signatures.ps1          this system's programs + all kit scripts
    pwsh tools/audit-signatures.ps1 -Csv                                         also save logs/signatures-<time>.csv
    powershell -ExecutionPolicy Bypass -File tools\audit-signatures.ps1 -VirusTotal    also look up program hashes on
                                                                                 virustotal.com (sends hashes, not files)
  Windows: programs are checked by Microsoft's Sysinternals Sigcheck when it's on the stick (setup-platform.ps1 -Only
  sigcheck) - the same Authenticode check SmartScreen / Smart App Control rely on, from a tool security teams already
  trust. Without it, PowerShell's own check is used. Scripts are always checked by PowerShell, which is what execution
  policy (AllSigned) enforces. macOS: codesign (Gatekeeper). Linux: no signing gate, so files are listed with their
  checksum only.
#>
param([switch]$Csv, [switch]$UnsignedOnly, [switch]$VirusTotal)
$ErrorActionPreference = 'Stop'
$Kit = Split-Path $PSScriptRoot -Parent
. (Join-Path $Kit 'openadapt/platform.ps1')
$p = Get-KitPlatform
$skip = '[\\/](site-packages|browsers|node_modules|cache|work|home)[\\/]'       # Python packages and Chromium: audited as a whole
function Get-Rel([string]$Full) { $Full.Substring($Kit.Length).TrimStart('\', '/') }
function Get-Short([string]$File) { (Get-FileHash $File -Algorithm SHA256).Hash.Substring(0, 16) }

# ---- what to check ----------------------------------------------------------------------------------------
$scripts = @(@('openadapt', 'tools') | ForEach-Object { Get-ChildItem (Join-Path $Kit $_) -Recurse -File -ErrorAction SilentlyContinue } |
             Where-Object { $_.Extension -in '.ps1', '.psm1' -and (Get-Rel $_.FullName) -notmatch $skip }) +
           @(Get-ChildItem $Kit -File -Filter *.ps1 -ErrorAction SilentlyContinue)
$progDirs = @(@{ Dir = (Get-KitBinDir); Deep = $true }, @{ Dir = (Join-Path $Kit 'tools'); Deep = $true },
              @{ Dir = (Join-Path $Kit 'openadapt/python'); Deep = $false }) | Where-Object { Test-Path $_.Dir }   # embeddable Python: all at the top

# ---- Sigcheck (Windows) -------------------------------------------------------------------------------------
$sigcheck = $null
if ($p.IsWindows) {
    $name = if ($p.Arch -eq 'arm64') { 'sigcheck64a' } else { 'sigcheck64' }
    $sc = Find-KitExe $name
    if ($sc) {
        $own = Get-AuthenticodeSignature $sc                       # the stick could have been tampered with: check the checker
        if ($own.Status -eq 'Valid' -and $own.SignerCertificate.Subject -match '(^|, )O=Microsoft Corporation(,|$)') { $sigcheck = $sc }
        else { Write-Host "Not using $sc : it isn't validly signed by Microsoft ($($own.Status)). Using PowerShell's check instead." -ForegroundColor Red }
    }
}
function Invoke-Sigcheck([string]$Dir, [bool]$Deep) {
    $out = [IO.Path]::GetTempFileName(); $errf = [IO.Path]::GetTempFileName()
    $a = @('-accepteula', '-nobanner', '-c', '-e', '-h')
    if ($Deep) { $a += '-s' }
    if ($VirusTotal) { $a += '-vt', '-v' }
    try {
        $pr = Start-Process -FilePath $sigcheck -ArgumentList ($a + "`"$Dir`"") -NoNewWindow -Wait -PassThru -RedirectStandardOutput $out -RedirectStandardError $errf
        $bytes = [IO.File]::ReadAllBytes($out)
        # Sysinternals tools write UTF-16 when their output is redirected; read either.
        $utf16 = ($bytes.Length -ge 2) -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or $bytes[1] -eq 0)
        $text = if ($utf16) { [Text.Encoding]::Unicode.GetString($bytes) } else { [Text.Encoding]::UTF8.GetString($bytes) }
        $rows = @($text.TrimStart([char]0xFEFF) -split "\r?\n" | Where-Object { $_.Trim() } | ConvertFrom-Csv)
        if (-not $rows -and $pr.ExitCode -ne 0) { throw "Sigcheck failed on $Dir (exit $($pr.ExitCode)): $((Get-Content $errf -Raw) -replace '\s+', ' ')" }
        $rows
    } finally { Remove-Item $out, $errf -ErrorAction SilentlyContinue }
}

$rows = New-Object System.Collections.Generic.List[object]
function Add-Row($Status, $Signer, $File, $Sha, $By, $Detail = '', $VT = '') {
    $rows.Add([pscustomobject]@{ Status = $Status; Signer = $Signer; File = $File; SHA256 = $Sha; CheckedBy = $By; Detail = $Detail; VirusTotal = $VT })
}

# ---- programs -------------------------------------------------------------------------------------------------
if ($sigcheck) {
    foreach ($d in $progDirs) {
        foreach ($r in Invoke-Sigcheck $d.Dir $d.Deep) {
            if (-not $r.Path -or -not $r.Path.StartsWith($Kit, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $rel = Get-Rel $r.Path
            if ($rel -match $skip) { continue }
            $v = "$($r.Verified)"
            $status = switch -Regex ($v) { '^Signed$' { 'Valid' } '^Unsigned$' { 'NotSigned' } default { 'NotTrusted' } }
            $sha = if ($r.SHA256) { "$($r.SHA256)".Substring(0, [math]::Min(16, "$($r.SHA256)".Length)).ToUpper() } else { Get-Short $r.Path }
            Add-Row $status "$($r.Publisher)" $rel $sha 'Sigcheck' $(if ($status -eq 'NotTrusted') { $v }) "$($r.'VT detection')"
        }
    }
} else {
    $progExt = if ($p.IsWindows) { '.exe', '.dll' } else { '', '.dylib', '.so' }
    $progs = foreach ($d in $progDirs) {
        $items = if ($d.Deep) { Get-ChildItem $d.Dir -Recurse -File -ErrorAction SilentlyContinue } else { Get-ChildItem $d.Dir -File -ErrorAction SilentlyContinue }
        $items | Where-Object { $_.Extension -in $progExt -and (Get-Rel $_.FullName) -notmatch $skip -and
            ($p.IsWindows -or $_.Extension -ne '' -or ((& file -b $_.FullName 2>$null) -match 'executable|Mach-O|ELF')) }
    }
    foreach ($f in $progs | Sort-Object FullName -Unique) {
        $status = ''; $signer = ''
        if ($p.IsWindows) {
            $s = Get-AuthenticodeSignature $f.FullName
            $status = "$($s.Status)"
            if ($s.SignerCertificate) { $signer = ($s.SignerCertificate.Subject -replace '^CN=("?)([^",]+).*', '$2') }
        } elseif ($p.OS -eq 'macos') {
            $c = & codesign -dv --verbose=2 $f.FullName 2>&1 | Out-String
            if ($c -match 'not signed') { $status = 'NotSigned' }
            elseif ($c -match 'Signature=adhoc') { $status = 'AdHoc'; $signer = '(this Mac)' }
            else { $status = 'Signed'; if ($c -match 'Authority=([^\r\n]+)') { $signer = $Matches[1] } }
        } else { $status = 'n/a (Linux)' }
        Add-Row $status $signer (Get-Rel $f.FullName) (Get-Short $f.FullName) $(if ($p.IsWindows) { 'PowerShell' } elseif ($p.OS -eq 'macos') { 'codesign' } else { '' })
    }
}

# ---- scripts ----------------------------------------------------------------------------------------------------
foreach ($f in $scripts | Sort-Object FullName -Unique) {
    $status = ''; $signer = ''
    if ($p.IsWindows) {
        $s = Get-AuthenticodeSignature $f.FullName
        $status = "$($s.Status)"
        if ($s.SignerCertificate) { $signer = ($s.SignerCertificate.Subject -replace '^CN=("?)([^",]+).*', '$2') }
    } elseif ($p.OS -eq 'macos') { $status = 'script (not checked by macOS)' }
    else { $status = 'n/a (Linux)' }
    Add-Row $status $signer (Get-Rel $f.FullName) (Get-Short $f.FullName) $(if ($p.IsWindows) { 'PowerShell' } else { '' })
}

# ---- report -----------------------------------------------------------------------------------------------------
$list = $rows.ToArray()
if ($UnsignedOnly) { $list = @($list | Where-Object { $_.Status -in 'NotSigned', 'HashMismatch', 'NotTrusted' }) }
$list | Sort-Object File | ForEach-Object {
    $c = switch -Regex ($_.Status) { '^Valid$|^Signed$' { 'Green' } '^AdHoc$|^n/a|script' { 'Gray' } default { 'Yellow' } }
    $vt = if ($_.VirusTotal -and $_.VirusTotal -notmatch '^0\|') { "  VT $($_.VirusTotal)" } else { '' }
    Write-Host ("{0,-13} {1,-32} {2}{3}" -f $_.Status, ($_.Signer -replace '^(.{30}).+', '$1..'), $_.File, $vt) -ForegroundColor $c
    if ($_.Detail) { Write-Host "              $($_.Detail)" -ForegroundColor DarkYellow }
}
$g = $list | Group-Object Status | ForEach-Object { "$($_.Name): $($_.Count)" }
Write-Host "`n$($list.Count) files. $($g -join ', ')"
if ($p.IsWindows) {
    Write-Host $(if ($sigcheck) { "Programs checked by Sysinternals Sigcheck ($sigcheck), scripts by PowerShell." }
                 else { 'Programs and scripts checked by PowerShell. For Microsoft Sigcheck: setup-platform.ps1 -Only sigcheck' }) -ForegroundColor DarkGray
    Write-Host "NotSigned scripts run fine with -ExecutionPolicy Bypass, but a PC whose policy is AllSigned refuses them. NotSigned programs are what Smart App Control / SmartScreen may block. tools\sign-kit.ps1 signs both." -ForegroundColor DarkGray
    if ($VirusTotal -and -not $sigcheck) { Write-Host '-VirusTotal needs Sigcheck; nothing was looked up.' -ForegroundColor Yellow }
}
if ($Csv) {
    $out = Join-Path $Kit ("openadapt/logs/signatures-{0:yyyyMMdd-HHmm}.csv" -f (Get-Date))
    New-Item -ItemType Directory -Force (Split-Path $out) | Out-Null
    $list | Sort-Object File | Export-Csv $out -NoTypeInformation; Write-Host "Saved: $out"
}
