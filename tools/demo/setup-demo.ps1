<#
  setup-demo.ps1 - get what the game demo needs (openadapt\skills\game-demo.ps1). No admin needed.
    powershell -ExecutionPolicy Bypass -File tools\demo\setup-demo.ps1
    powershell -ExecutionPolicy Bypass -File tools\demo\setup-demo.ps1 -NoStore     skip the Microsoft Store games
  - SkiFree 1.04 (Windows): from its author's own site, ski.ihoc.net (Chris Pirih kept the rights and gives it away).
    Kept only if its SHA-256 matches the one published in the Windows Package Manager (winget) catalog.
  - Microsoft Minesweeper and Microsoft Solitaire Collection (Windows): free from the Microsoft Store via winget,
    installed for this user only. Your organization may block the Store; the demo then uses the kit's own versions.
  - Pillow and NumPy in the kit's Python (screen pictures for SkiFree), and Playwright, which plays the kit's own
    Minesweeper and Solitaire pages in Edge or Chrome (already on the PC: no browser is downloaded).
  The Microsoft Entertainment Pack itself is not downloaded: Microsoft still owns it, and copies online aren't licensed.
#>
param([switch]$NoStore)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Kit = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
. (Join-Path $Kit 'openadapt/platform.ps1')
$p = Get-KitPlatform
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
function Say([string]$What, [bool]$Ok, [string]$Detail) { Write-Host ("  {0,-24} {1,-5} {2}" -f $What, $(if ($Ok) { 'OK' } else { 'NO' }), $Detail) -ForegroundColor $(if ($Ok) { 'Green' } else { 'Yellow' }) }

# ---- Python packages ----------------------------------------------------------------------------------------------
$py = Get-KitPython
if (-not $py) { throw 'No kit Python. Run openadapt\setup-openadapt.ps1 (Windows) or setup-platform.ps1 -OpenAdapt first.' }
$have = & { $ErrorActionPreference = 'Continue'; & $py -c "import PIL, numpy, playwright; print('ok')" 2>$null }
if ("$have" -ne 'ok') {
    Write-Host 'Adding Pillow, NumPy and Playwright to the kit Python (about 60 MB) ...' -ForegroundColor Cyan
    & $py -m pip install --no-warn-script-location --disable-pip-version-check pillow numpy playwright
}
$have = & { $ErrorActionPreference = 'Continue'; & $py -c "import PIL, numpy, playwright; print('ok')" 2>$null }
Say 'Python packages' ("$have" -eq 'ok') $(if ("$have" -eq 'ok') { 'Pillow, NumPy, Playwright' } else { 'missing: Pillow/NumPy/Playwright (see above)' })

# ---- SkiFree ------------------------------------------------------------------------------------------------------
if ($p.IsWindows) {
    $url = 'https://ski.ihoc.net/ski32.zip'
    $want = '74B39AF5A3D7D1E96DB70D4946326D0D88A51B34CB9EB86F316EFCC0D44133D3'     # winget catalog: ChrisPirih.SkiFree 1.04
    $dest = Join-Path $Kit 'bin/windows-x64/skifree/1.04'
    $exe = Join-Path $dest 'ski32.exe'
    if (Test-Path (Join-Path $dest '.verified')) { Say 'SkiFree' $true $exe }
    else {
        $tmp = Join-Path ([IO.Path]::GetTempPath()) "occ-ski32-$([guid]::NewGuid().ToString('N').Substring(0, 8)).zip"
        try {
            Invoke-WebRequest $url -OutFile $tmp -UseBasicParsing
            $got = (Get-FileHash $tmp -Algorithm SHA256).Hash
            if ($got -ne $want) { Say 'SkiFree' $false "the download doesn't match the published checksum (got $($got.Substring(0, 12))...); not installed. The author may have rebuilt it: see https://ski.ihoc.net" }
            else {
                New-Item -ItemType Directory -Force $dest | Out-Null
                Expand-Archive $tmp -DestinationPath $dest -Force
                $found = Get-ChildItem $dest -Recurse -Filter 'ski32.exe' | Select-Object -First 1
                if ($found -and $found.FullName -ne $exe) { Move-Item $found.FullName $exe -Force }
                [IO.File]::WriteAllText((Join-Path $dest '.verified'), "ski32.zip sha256 $got (winget ChrisPirih.SkiFree 1.04)`n")
                Unblock-KitFiles $dest
                Say 'SkiFree' $true "$exe (checksum matches)"
                $sig = Get-AuthenticodeSignature $exe
                if ($sig.Status -ne 'Valid') {
                    Write-Host '    Note: ski32.exe is from 2005 and unsigned. Smart App Control or antivirus may block it (its author explains the' -ForegroundColor DarkGray
                    Write-Host '    false alarms on ski.ihoc.net). If the demo says SkiFree did not start, that is why; the other two games still run.' -ForegroundColor DarkGray
                }
            }
        } catch { Say 'SkiFree' $false "download failed: $($_.Exception.Message)" }
        finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
    }
} else { Say 'SkiFree' $false 'Windows only (the demo skips it here)' }

# ---- Microsoft Store games ----------------------------------------------------------------------------------------
if ($p.IsWindows -and -not $NoStore) {
    $winget = Get-Command winget -ErrorAction SilentlyContinue
    $apps = @(@{ Name = 'Microsoft Minesweeper'; Id = '9WZDNCRFHWCN'; Like = 'Microsoft.MicrosoftMinesweeper_*' },
              @{ Name = 'Microsoft Solitaire Collection'; Id = '9WZDNCRFHWD2'; Like = 'Microsoft.MicrosoftSolitaireCollection_*' })
    foreach ($a in $apps) {
        $there = try { Get-StartApps | Where-Object { $_.AppID -like $a.Like } | Select-Object -First 1 } catch { $null }
        if ($there) { Say $a.Name $true 'already installed'; continue }
        if (-not $winget) { Say $a.Name $false 'winget (App Installer) is missing; install it from the Store, or skip (-NoStore)'; continue }
        Write-Host "Installing $($a.Name) from the Microsoft Store (for this user) ..." -ForegroundColor Cyan
        & { $ErrorActionPreference = 'Continue'; & $winget.Source install --id $a.Id --source msstore --accept-package-agreements --accept-source-agreements --silent 2>&1 | Out-Host }
        $there = try { Get-StartApps | Where-Object { $_.AppID -like $a.Like } | Select-Object -First 1 } catch { $null }
        Say $a.Name ([bool]$there) $(if ($there) { 'installed' } else { "not installed (exit $LASTEXITCODE): the Store may be blocked here; the demo uses the kit's own version" })
    }
}
Write-Host "`nRun the demo: on the page ask 'show me what you can do' (or press Use on it in MY TASKS), or" -ForegroundColor Cyan
Write-Host '  powershell -ExecutionPolicy Bypass -File openadapt\skills\game-demo.ps1' -ForegroundColor Cyan
