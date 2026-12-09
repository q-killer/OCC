<#
  fetch.ps1 - download a file (an archive, an installer zip, a driver pack, a document), check it, and unpack it.
  No admin. It never runs what it downloads.
    & "$env:OCC_KIT\tools\fetch.ps1" https://example.com/x.zip                       into the kit's downloads\
    ... -Out D:\Work                                                                 into a folder (or -Out D:\Work\name.zip)
    ... -Sha256 <hash>                                                               must match, else the file is removed
    ... -Extract [-To <folder>] [-Force]                                             unpack zip, tar(.gz/.xz/.bz2), 7z, rar
  How: Windows' own curl.exe (resumes a broken download, retries, follows redirects, gives up on a stall under 1 KB/s
  for 60 s and starts once more from scratch), else Invoke-WebRequest.
  The checksum is the one you give, or one published next to the file (<url>.sha256 / .sha256sum) if there is one.
  The file gets Windows' "downloaded from the internet" mark (Zone.Identifier), as a browser download would, so
  SmartScreen and Office still treat it as internet content. Unpacking refuses paths that climb out of the target
  folder, and never writes into a folder that already has files unless -Force. Log: logs\fetch.txt
#>
param(
    [Parameter(Mandatory, Position = 0)][string]$Url,
    [string]$Out,
    [string]$Sha256,
    [switch]$Extract,
    [string]$To,
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$Kit = Split-Path $PSScriptRoot -Parent
$LogFile = Join-Path $Kit 'logs\fetch.txt'; New-Item -ItemType Directory -Force (Split-Path $LogFile) | Out-Null
function Say([string]$m) { Write-Host $m; Add-Content $LogFile "$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))  $m" }
$IsWin = ($PSVersionTable.PSEdition -eq 'Desktop') -or $IsWindows
if ($Url -notmatch '^https?://') { throw "Not a web address: $Url" }
if ($Sha256 -and $Sha256.Trim() -notmatch '^[0-9a-fA-F]{64}$') { throw "-Sha256 must be the 64-character SHA-256 of the file, not '$Sha256'. Leave it out to use a published checksum, if any." }
if ($Url -match '^http://') { Write-Warning 'Plain http: the download can be altered on the way. Prefer https, and check a checksum.' }

# ---- where it goes ----------------------------------------------------------------------------------------------
$name = [Uri]::UnescapeDataString(([Uri]$Url).Segments[-1]) -replace '[\\/:*?"<>|]', '_'
if (-not $name -or $name -eq '/') { $name = 'download' }
if (-not $Out) { $Out = Join-Path $Kit 'downloads' }
$file = if ((Test-Path -LiteralPath $Out -PathType Container) -or $Out -match '[\\/]$' -or -not [IO.Path]::GetExtension($Out)) {
    New-Item -ItemType Directory -Force $Out | Out-Null; Join-Path $Out $name } else { New-Item -ItemType Directory -Force (Split-Path $Out) | Out-Null; $Out }
$part = "$file.part"
if ((Test-Path -LiteralPath $file) -and -not $Force) { throw "$file already exists (use -Force to download again)." }

# ---- download (resumable) ------------------------------------------------------------------------------------------
Say "Downloading $Url"
$curl = if ($IsWin) { Join-Path $env:SystemRoot 'System32\curl.exe' } else { (Get-Command curl -ErrorAction SilentlyContinue).Source }
if ($curl -and (Test-Path $curl)) {
    & $curl --fail --location --retry 3 --retry-delay 3 --connect-timeout 30 --speed-limit 1024 --speed-time 60 --continue-at - --silent --show-error --output $part $Url
    if ($LASTEXITCODE -in 22, 28, 33) {                           # can't resume (range refused, or stalled under 1 KB/s for 60 s): start over
        Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
        & $curl --fail --location --retry 3 --retry-delay 3 --connect-timeout 30 --speed-limit 1024 --speed-time 60 --silent --show-error --output $part $Url
    }
    if ($LASTEXITCODE -ne 0) { throw "Download failed (curl exit $LASTEXITCODE). A partial file stays as $part; run again to resume." }
} else {
    Invoke-WebRequest $Url -OutFile $part -UseBasicParsing -TimeoutSec 600
}
Move-Item -LiteralPath $part -Destination $file -Force
$bytes = (Get-Item -LiteralPath $file).Length
$hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLower()
Say "  saved $file ($([math]::Round($bytes / 1MB, 2)) MB), sha256 $hash"

# ---- checksum --------------------------------------------------------------------------------------------------
$verified = 'no checksum given or published'
if (-not $Sha256) {
    foreach ($s in "$Url.sha256", "$Url.sha256sum") {
        try {
            $t = (Invoke-WebRequest $s -UseBasicParsing -TimeoutSec 20).Content
            if ($t -is [byte[]]) { $t = [Text.Encoding]::ASCII.GetString($t) }
            $m = [regex]::Match([string]$t, '\b[0-9a-fA-F]{64}\b')
            if ($m.Success) { $Sha256 = $m.Value; Say "  published checksum: $s"; break }
        } catch { }
    }
}
if ($Sha256) {
    if ($Sha256.Trim().ToLower() -ne $hash) {
        Remove-Item -LiteralPath $file -Force
        throw "CHECKSUM MISMATCH: expected $($Sha256.Trim().ToLower()), got $hash. The file was removed."
    }
    $verified = 'sha256 matches'
}
Say "  checksum: $verified"

# ---- mark it as downloaded from the internet (what a browser does) -------------------------------------------------
if ($IsWin) {
    try { Set-Content -LiteralPath $file -Stream 'Zone.Identifier' -Value "[ZoneTransfer]`r`nZoneId=3`r`nHostUrl=$Url" -ErrorAction Stop } catch { }
}

# ---- unpack ----------------------------------------------------------------------------------------------------
$result = [ordered]@{ file = $file; bytes = $bytes; sha256 = $hash; verified = $verified }
if ($Extract) {
    $base = [IO.Path]::GetFileName($file) -replace '\.(tar\.gz|tar\.xz|tar\.bz2|tgz|zip|7z|rar|tar)$', ''
    if (-not $To) { $To = Join-Path (Split-Path $file) $base }
    if ((Test-Path -LiteralPath $To) -and @(Get-ChildItem -LiteralPath $To -Force).Count -and -not $Force) { throw "$To already has files (use -To <new folder> or -Force)." }
    New-Item -ItemType Directory -Force $To | Out-Null
    $lower = $file.ToLower()
    $tar = if ($IsWin) { Join-Path $env:SystemRoot 'System32\tar.exe' } else { 'tar' }
    if ($lower -match '\.(7z|rar)$') {
        $7z = Get-Command 7z -ErrorAction SilentlyContinue
        if (-not $7z) { $s = Join-Path $env:USERPROFILE 'scoop\shims\7z.exe'; if (Test-Path $s) { $7z = $s } }
        if (-not $7z) { throw '7z/rar archives need 7-Zip: tools\get.bat 7z (no admin).' }
        & $7z x $file "-o$To" -y -bd | Out-Null                       # 7-Zip skips entries with ".." or absolute paths
        if ($LASTEXITCODE -gt 1) { throw "7-Zip failed (exit $LASTEXITCODE)." }
    } elseif ($lower -match '\.(zip|tar|tgz|tar\.gz|tar\.xz|tar\.bz2)$') {
        # bsdtar (Windows' tar.exe) refuses absolute paths and ".." entries unless -P is given; it is never given here.
        & $tar -xf $file -C $To
        if ($LASTEXITCODE -ne 0) { throw "Unpacking failed (tar exit $LASTEXITCODE)." }
    } else { throw "Don't know how to unpack $([IO.Path]::GetExtension($file)) files." }
    $top = @(Get-ChildItem -LiteralPath $To -Force)
    $count = @(Get-ChildItem -LiteralPath $To -Recurse -File -Force).Count
    Say "  unpacked $count files into $To"
    $result.extracted = $To; $result.files = $count; $result.top = @($top | Select-Object -First 15 | ForEach-Object { $_.Name })
}
$result | ConvertTo-Json -Depth 3
