<#
  setup-platform.ps1 - put each system's programs on the stick, so one stick runs on Windows, macOS and Linux.
  Programs go in bin\<system>\ ; models, journeys, logs and settings are shared by all systems.
  Every download comes from the project's own GitHub release and is checked against the SHA-256 GitHub publishes for
  it (or the project's checksum file). A file that doesn't match is deleted and nothing from it is used.
  Exception: Sysinternals Sigcheck (Windows, for tools\audit-signatures.ps1) has no published checksum; instead every
  program in it must carry a valid Microsoft Corporation signature, which can only be checked on Windows.

    powershell -ExecutionPolicy Bypass -File setup-platform.ps1                      this system only
    powershell -ExecutionPolicy Bypass -File setup-platform.ps1 -All                 Windows + Mac (Apple Silicon) + Linux
    pwsh setup-platform.ps1 -Targets macos-arm64,linux-x64 -OpenAdapt                + the kit's Python (only on the system
                                                                                      you're running on: pip installs have
                                                                                      to run on their own system)
  Run it from Windows to fill the stick for every system; run it once on a Mac with -OpenAdapt to add Python there.
  Needs nothing installed and no admin/root. The stick should be exFAT so every system can read and write it.
#>
[CmdletBinding()]
param(
    [ValidateSet('windows-x64', 'macos-arm64', 'macos-x64', 'linux-x64', 'linux-arm64')][string[]]$Targets,
    [switch]$All,
    [ValidateSet('pwsh', 'ollama', 'node', 'python', 'sigcheck')][string[]]$Only,
    [switch]$OpenAdapt,
    [switch]$Update,             # re-fetch a tool even when a verified copy is already installed (chase the latest upstream)
    [switch]$ListOnly            # show what would be downloaded, download nothing
)
$ErrorActionPreference = 'Stop'
$Kit = $PSScriptRoot
if (-not $Kit -or -not (Test-Path (Join-Path $Kit 'openadapt'))) { throw "Run this from the kit's top folder (the one with openadapt\ in it)." }
. (Join-Path $Kit 'openadapt/platform.ps1')
$here = (Get-KitPlatform).Key
if ($All) { $Targets = 'windows-x64', 'macos-arm64', 'linux-x64' }
if (-not $Targets) { $Targets = @($here) }
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
$ProgressPreference = 'SilentlyContinue'

# What to fetch, per system. Patterns match release file names, so new versions are picked up without editing this.
$triple = @{ 'windows-x64' = 'x86_64-pc-windows-msvc'; 'macos-arm64' = 'aarch64-apple-darwin'; 'macos-x64' = 'x86_64-apple-darwin'
             'linux-x64' = 'x86_64-unknown-linux-gnu'; 'linux-arm64' = 'aarch64-unknown-linux-gnu' }
$ps = @{ 'macos-arm64' = 'osx-arm64'; 'macos-x64' = 'osx-x64'; 'linux-x64' = 'linux-x64'; 'linux-arm64' = 'linux-arm64' }
$ol = @{ 'windows-x64' = 'windows-amd64\.zip'; 'macos-arm64' = 'darwin\.tgz'; 'macos-x64' = 'darwin\.tgz'
         'linux-x64' = 'linux-amd64\.(tgz|tar\.zst)'; 'linux-arm64' = 'linux-arm64\.(tgz|tar\.zst)' }
$nd = @{ 'windows-x64' = 'win-x64\.zip'; 'macos-arm64' = 'darwin-arm64\.tar\.gz'; 'macos-x64' = 'darwin-x64\.tar\.gz'
         'linux-x64' = 'linux-x64\.tar\.xz'; 'linux-arm64' = 'linux-arm64\.tar\.xz' }
function Get-Plan([string]$t) {
    $p = @()
    if ($t -notlike 'windows-*') { $p += @{ Id = 'pwsh'; Repo = 'PowerShell/PowerShell'; Pattern = "^powershell-7\.\d+\.\d+-$($ps[$t])\.tar\.gz$" } }  # Windows uses its built-in PowerShell
    $p += @{ Id = 'ollama'; Repo = 'ollama/ollama'; Pattern = "^ollama-$($ol[$t])$" }
    $p += @{ Id = 'node'; NodeJs = $true; Pattern = "^node-v24\.\d+\.\d+-$($nd[$t])$" }     # for the Microsoft 365 connector
    if ($t -eq 'windows-x64') { $p += @{ Id = 'sigcheck'; Sysinternals = 'https://download.sysinternals.com/files/Sigcheck.zip' } }
    if ($OpenAdapt -and $t -ne 'windows-x64') {   # Windows has setup-openadapt.ps1 (embeddable Python)
        $p += @{ Id = 'python'; Repo = 'astral-sh/python-build-standalone'; Pattern = "^cpython-3\.12\.\d+\+\d+-$($triple[$t])-install_only\.tar\.gz$" }
    }
    if ($Only) { $p = @($p | Where-Object { $Only -contains $_.Id }) }
    $p
}

$relCache = @{}
function Get-Release([string]$repo) {
    if (-not $relCache[$repo]) {
        $h = @{ 'User-Agent' = 'fieldkit-setup'; Accept = 'application/vnd.github+json' }
        $relCache[$repo] = Invoke-RestMethod "https://api.github.com/repos/$repo/releases/latest" -Headers $h -TimeoutSec 30
    }
    $relCache[$repo]
}
function Get-ExpectedSha($rel, $asset) {
    if ($asset.digest -match '^sha256:([0-9a-f]{64})$') { return $Matches[1] }
    # Fall back to a checksum file in the same release (sha256sum.txt, SHA256SUMS, <file>.sha256 ...)
    $sumAsset = @($rel.assets) | Where-Object { $_.name -match '(?i)(sha256|checksum|hashes)' -and $_.size -lt 2MB } |
                Sort-Object { if ($_.name -eq "$($asset.name).sha256") { 0 } else { 1 } } | Select-Object -First 3
    foreach ($s in $sumAsset) {
        try {
            $txt = Invoke-WebRequest $s.browser_download_url -UseBasicParsing -TimeoutSec 30
            $body = if ($txt.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($txt.Content) } else { [string]$txt.Content }
            foreach ($line in $body -split "`n") {
                if ($line -match '([0-9a-fA-F]{64})' -and ($line -match [regex]::Escape($asset.name) -or $s.name -eq "$($asset.name).sha256")) { return $Matches[1].ToLower() }
            }
        } catch { }
    }
    $null
}
function Expand-Download([string]$file, [string]$dest) {
    New-Item -ItemType Directory -Force $dest | Out-Null
    if ($file -like '*.zip') {
        # Windows' own tar.exe (Windows 10 1803+) unpacks zips many times faster than Expand-Archive (Ollama is ~1.5GB)
        $wtar = if ($env:SystemRoot) { Join-Path $env:SystemRoot 'System32\tar.exe' }
        if ($wtar -and (Test-Path $wtar)) { & $wtar -xf $file -C $dest; if ($LASTEXITCODE -eq 0) { return } }
        Expand-Archive $file -DestinationPath $dest -Force; return
    }
    $tar = (Get-Command tar -ErrorAction SilentlyContinue).Source            # Windows 10+ ships tar.exe (bsdtar)
    if (-not $tar) { throw "No 'tar' on this system to unpack $(Split-Path $file -Leaf)." }
    & $tar -xf $file -C $dest
    if ($LASTEXITCODE -ne 0) { throw "Couldn't unpack $(Split-Path $file -Leaf)$(if ($file -like '*.zst') { ' (this tar has no zstd support)' })." }
}

$results = New-Object System.Collections.Generic.List[object]
foreach ($t in $Targets) {
    Write-Host "== $t" -ForegroundColor Cyan
    $bin = Join-Path $Kit "bin/$t"
    foreach ($item in (Get-Plan $t)) {
        $row = [ordered]@{ System = $t; Program = $item.Id; Version = ''; Result = '' }
        try {
            # Reuse any verified copy already in the kit: a point release upstream shouldn't trigger a fresh download
            # (Ollama is ~1.5 GB). Pass -Update to chase the newest upstream release on purpose. Sigcheck keeps its own
            # freshness check below; -ListOnly still reports what it would fetch.
            if (-not $item.Sysinternals -and -not $Update -and -not $ListOnly) {
                $have = Get-ChildItem (Join-Path $bin $item.Id) -Recurse -Depth 2 -Filter '.verified' -Force -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($have) { $row.Version = Split-Path $have.DirectoryName -Leaf; $row.Result = 'already there'; $results.Add([pscustomobject]$row); continue }
            }
            if ($item.Sysinternals) {
                $row.Version = 'latest'
                if ($ListOnly) { $row.Result = "would get $($item.Sysinternals)"; $results.Add([pscustomobject]$row); continue }
                $have = Get-ChildItem (Join-Path $bin $item.Id) -Recurse -Depth 2 -Filter '.verified' -Force -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($have) { $row.Version = Split-Path $have.DirectoryName -Leaf; $row.Result = 'already there'; $results.Add([pscustomobject]$row); continue }
                if (-not (Get-KitPlatform).IsWindows) { throw 'its Microsoft signature can only be checked on Windows; run this part there' }
                $tmp = Join-Path ([IO.Path]::GetTempPath()) "fk-$($item.Id)-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
                Write-Host "  $($item.Id): $($item.Sysinternals) ..."
                Invoke-WebRequest $item.Sysinternals -OutFile "$tmp.zip" -UseBasicParsing
                Expand-Archive "$tmp.zip" -DestinationPath $tmp -Force
                Remove-Item "$tmp.zip" -Force
                $exes = @(Get-ChildItem $tmp -File -Filter *.exe)
                $bad = @($exes | Where-Object { $s = Get-AuthenticodeSignature $_.FullName
                    $s.Status -ne 'Valid' -or $s.SignerCertificate.Subject -notmatch '(^|, )O=Microsoft Corporation(,|$)' })
                if (-not $exes -or $bad) { Remove-Item $tmp -Recurse -Force; throw "not signed by Microsoft ($(($bad | ForEach-Object Name) -join ', ')) - deleted" }
                $row.Version = (Get-Item (Join-Path $tmp 'sigcheck64.exe')).VersionInfo.FileVersion -replace '[^\d.]', ''
                $dest = Join-Path $bin "$($item.Id)/$($row.Version)"
                New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
                if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
                Copy-Item $tmp $dest -Recurse                # temp is on C:, the stick isn't: Move-Item can't cross drives
                Remove-Item $tmp -Recurse -Force
                [IO.File]::WriteAllText((Join-Path $dest '.verified'), "Sigcheck.zip: $($exes.Count) programs, Authenticode Valid, Microsoft Corporation`n")
                Unblock-KitFiles $dest
                $row.Result = 'ok (signed by Microsoft)'
                $results.Add([pscustomobject]$row)
                Write-Host ("  {0,-7} {1}" -f $item.Id, $row.Result) -ForegroundColor Green
                continue
            }
            if ($item.NodeJs) {
                # Node.js publishes on nodejs.org, not GitHub: the release's SHASUMS256.txt lists every file's SHA-256.
                $base = 'https://nodejs.org/dist/latest-v24.x'
                if (-not $relCache['node']) { $relCache['node'] = [string](Invoke-RestMethod "$base/SHASUMS256.txt" -TimeoutSec 30) }
                $line = ($relCache['node'] -split "`n") | Where-Object { ($_ -split '\s+')[-1] -match $item.Pattern } | Select-Object -First 1
                if (-not $line) { throw "no Node.js file matching $($item.Pattern)" }
                $sha, $file = ($line.Trim() -split '\s+')
                $rel = [pscustomobject]@{ tag_name = ($file -replace '^node-(v[\d.]+)-.*', '$1'); assets = @() }
                $asset = [pscustomobject]@{ name = $file; size = 0; browser_download_url = "$base/$file"; digest = "sha256:$($sha.ToLower())" }
            } else {
                $rel = Get-Release $item.Repo
                $asset = @($rel.assets) | Where-Object { $_.name -match $item.Pattern } | Select-Object -First 1
            }
            if (-not $asset) { throw "no file matching $($item.Pattern) in $($item.Repo) $($rel.tag_name)" }
            $row.Version = $rel.tag_name
            $dest = Join-Path $bin "$($item.Id)/$($rel.tag_name)"
            if ($ListOnly) { $row.Result = "would get $($asset.name)$(if ($asset.size) { " ($([math]::Round($asset.size / 1MB))MB)" })"; $results.Add([pscustomobject]$row); continue }
            if (Test-Path (Join-Path $dest '.verified')) { $row.Result = 'already there'; $results.Add([pscustomobject]$row); continue }
            $want = Get-ExpectedSha $rel $asset
            if (-not $want) { throw "the release publishes no checksum for $($asset.name); not installing an unverifiable file" }
            $tmp = Join-Path ([IO.Path]::GetTempPath()) "fk-$($asset.name)"
            Write-Host "  $($item.Id): $($asset.name)$(if ($asset.size) { " ($([math]::Round($asset.size / 1MB))MB)" })..."
            Invoke-WebRequest $asset.browser_download_url -OutFile $tmp -UseBasicParsing
            $got = (Get-FileHash $tmp -Algorithm SHA256).Hash.ToLower()
            if ($got -ne $want) { Remove-Item $tmp -Force; throw "checksum mismatch (got $got, expected $want) - deleted" }
            Expand-Download $tmp $dest
            Remove-Item $tmp -Force
            [IO.File]::WriteAllText((Join-Path $dest '.verified'), "$($asset.name) sha256 $got`n")
            if ($t -eq $here) { Unblock-KitFiles $dest }     # quarantine/ad-hoc signing must run on that system itself
            $row.Result = "ok (sha256 $($got.Substring(0, 12))...)"
        } catch { $row.Result = "FAILED: $($_.Exception.Message)" }
        $results.Add([pscustomobject]$row)
        Write-Host ("  {0,-7} {1}" -f $item.Id, $row.Result) -ForegroundColor $(if ($row.Result -like 'FAILED*') { 'Red' } else { 'Green' })
    }
}

# The kit's Python packages (notices): pip has to run on the system it's for.
if ($OpenAdapt -and -not $ListOnly) {
    if ($here -eq 'windows-x64') { Write-Host "On Windows, use openadapt\setup-openadapt.ps1 for the kit's Python." -ForegroundColor Yellow }
    else {
        $py = Get-KitPython
        if (-not $py) { Write-Host 'Python for this system is missing; nothing to install into.' -ForegroundColor Red }
        else {
            Write-Host "Installing Apprise (notices) into $py ..."
            & $py -m pip install --upgrade apprise
            if ($LASTEXITCODE -eq 0) { Unblock-KitFiles (Join-Path $Kit "bin/$here/python") }
            $results.Add([pscustomobject]@{ System = $here; Program = 'python pkgs'; Version = ''; Result = $(if ($LASTEXITCODE -eq 0) { 'ok' } else { 'FAILED: pip' }) })
        }
    }
}
Write-Host ''
$results | ForEach-Object { Write-Host ("{0,-12} {1,-9} {2,-12} {3}" -f $_.System, $_.Program, $_.Version, $_.Result) -ForegroundColor $(if ($_.Result -like 'FAILED*') { 'Red' } else { 'Gray' }) }
if ($Targets -contains 'macos-arm64' -or $Targets -contains 'macos-x64') {
    if ($here -notlike 'macos-*') { Write-Host "Mac: the first time on a Mac, open Open-Cruise-Control.command once; it clears the download marks and ad-hoc signs the programs (Apple Silicon won't run unsigned ones)." -ForegroundColor Yellow }
}
