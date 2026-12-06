# setup-goose.ps1 - installs the Goose CLI into this folder (portable: nothing goes in Program Files or AppData).
# Run from the kit:  powershell -ExecutionPolicy Bypass -File tools\goose\setup-goose.ps1
[CmdletBinding()]
param(
    [string]$Version = 'v1.56.0',
    # SHA-256 from the v1.56.0 release page. The GitHub API's digest is preferred when reachable.
    [string]$PinnedSha = '76fbb942579f5851b6593ab0f97b7bd7317d700132443dfa37aa1cddb8af04da'
)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
if (-not $root -or -not (Test-Path $root)) { throw "Can't tell which folder this script is in; run it with -File." }
$asset = 'goose-x86_64-pc-windows-msvc.zip'
$dest = Join-Path $root $Version                       # each version gets its own folder, so no stale files mix in
$url = "https://github.com/aaif-goose/goose/releases/download/$Version/$asset"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$exe = if (Test-Path $dest) { Get-ChildItem $dest -Recurse -Filter goose.exe -ErrorAction SilentlyContinue | Select-Object -First 1 }
if (-not $exe) {
    $zip = Join-Path $env:TEMP "fk-goose-$Version.zip"
    Write-Host "Downloading $asset ($Version)..."
    $ProgressPreference = 'SilentlyContinue'            # PS 5.1's progress bar makes downloads ~10x slower
    Invoke-WebRequest -UseBasicParsing $url -OutFile $zip

    $apiSha = $null
    try {
        $rel = Invoke-RestMethod "https://api.github.com/repos/aaif-goose/goose/releases/tags/$Version" -TimeoutSec 15
        $apiSha = (@($rel.assets) | Where-Object { $_.name -eq $asset } | Select-Object -First 1).digest -replace '^sha256:', ''
    } catch { Write-Host "  (GitHub API not reachable; using the pinned checksum)" }
    if ($apiSha -and $PinnedSha -and $apiSha -ne $PinnedSha) { Write-Warning "Pinned checksum differs from GitHub's; using GitHub's ($apiSha)." }
    $want = if ($apiSha) { $apiSha } else { $PinnedSha }
    $got = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
    if (-not $want -or $got -ne $want.ToLower()) {
        Remove-Item $zip -Force
        throw "Checksum mismatch for $asset (got $got, expected $want). Nothing was installed. Compare with the release page: https://github.com/aaif-goose/goose/releases/tag/$Version"
    }
    Write-Host "  checksum OK ($got)"
    New-Item -ItemType Directory -Force $dest | Out-Null
    Expand-Archive $zip -DestinationPath $dest -Force
    Remove-Item $zip -Force
    $exe = Get-ChildItem $dest -Recurse -Filter goose.exe | Select-Object -First 1
    if (-not $exe) { throw "goose.exe wasn't in the download (looked in $dest)." }
}
# Downloaded files carry a "from the internet" mark that SmartScreen / Smart App Control check; the hash above is the real check.
Get-ChildItem $dest -Recurse -File | Unblock-File
$rel = $exe.FullName.Substring($root.Length).TrimStart('\')
[IO.File]::WriteAllText((Join-Path $root 'current.txt'), $rel, (New-Object Text.UTF8Encoding($false)))

$sig = Get-AuthenticodeSignature $exe.FullName
Write-Host "goose.exe: $($exe.FullName)"
Write-Host "  signature: $($sig.Status)$(if ($sig.SignerCertificate) { ' - ' + $sig.SignerCertificate.Subject })"

$start = Get-Date
$out = & { $ErrorActionPreference = 'Continue'; & $exe.FullName --version 2>&1 | ForEach-Object { "$_" } }
if ($LASTEXITCODE -eq 0 -and $out) {
    Write-Host "  runs: $($out -join ' ')" -ForegroundColor Green
    Write-Host "`nNext:  tools\goose\goose.bat           (chat with Goose on the best model for this PC)"
    Write-Host "       tools\goose\test-goose.bat      (top-to-bottom test)"
} else {
    Write-Host "  goose.exe didn't run: $($out -join ' ')" -ForegroundColor Red
    try {
        $ev = Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-CodeIntegrity/Operational'; StartTime = $start.AddSeconds(-5) } -ErrorAction Stop |
              Where-Object { $_.Id -in 3033, 3077, 3089 } | Select-Object -First 3
        if ($ev) { Write-Host "  Windows blocked it (Smart App Control / Code Integrity):"; $ev | ForEach-Object { Write-Host "   [$($_.Id)] $($_.Message.Split("`n")[0])" } }
    } catch { }
}
