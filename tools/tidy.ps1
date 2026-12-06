<#
  tidy.ps1 - clear out what the kit no longer uses. Shows everything first; changes nothing without -Apply.
    powershell -ExecutionPolicy Bypass -File tools\tidy.ps1                  show what would go
    powershell -ExecutionPolicy Bypass -File tools\tidy.ps1 -Apply           old top-level files -> _archive\<date>\ (kept)
    powershell -ExecutionPolicy Bypass -File tools\tidy.ps1 -Apply -Tools    also DELETE retired tools (asks you to type DELETE)
  Only the exact names listed below are touched. Anything else is left alone and listed, for you to decide.
#>
param([switch]$Apply, [switch]$Tools)
$ErrorActionPreference = 'Stop'
$Kit = Split-Path $PSScriptRoot -Parent
if (-not (Test-Path (Join-Path $Kit 'openadapt/ask.ps1')) -or -not (Test-Path (Join-Path $Kit 'Open-Cruise-Control.bat'))) {
    throw "This doesn't look like the Open Cruise Control folder ($Kit). Nothing was moved."
}
# name -> why it can go
$legacy = [ordered]@{
    'start-kit.bat'     = 'old launcher (now Open-Cruise-Control.bat)'
    'start-kit.sh'      = 'old launcher (now Open-Cruise-Control.sh)'
    'start-kit.command' = 'old launcher (now Open-Cruise-Control.command)'
    'launch.bat'        = 'first toolkit launcher (llama-server + Slax VM), replaced by the page'
    'launch.ps1'        = 'first toolkit launcher (llama-server + Slax VM), replaced by the page'
    'detect.ps1'        = 'first hardware detection, replaced by openadapt/platform.ps1'
    'profiles.json'     = 'model profiles for the first launcher, replaced by the fit table in llm.ps1'
    'collect.ps1'       = 'first read-only collector, replaced by the "Assess this PC" task'
    'metal'             = 'Slax boot scripts for the first toolkit'
    'openadapt\journeys\09-image' = 'the "Make an image" task (retired: not needed)'
    'openadapt\skills\image-gen.ps1' = 'its ComfyUI script'
    'openadapt\skills\comfy'         = 'its ComfyUI workflow folder'
    'openadapt\capability-bench.ps1' = 'older research bench (compare-models.ps1 replaced it; it still tested the retired image task)'
    'openadapt\browsers'             = 'Chromium for the browser teaching engine (removed in v7.1)'
    'openadapt\home'                 = "the browser teaching engine's keys and receipts (removed in v7.1)"
}
$keep = 'openadapt', 'tools', 'bin', 'models', 'browsers', '_archive', 'assets', 'Open-Cruise-Control.bat', 'Open-Cruise-Control.sh', 'Open-Cruise-Control.command',
        'START-HERE.txt', 'IT-ADMIN.txt', 'README.md', 'ask.bat', 'setup-platform.ps1', 'test-platform.ps1',
        'install-occ.ps1', 'install-occ.bat', 'logs', 'removed-files.txt'
$dest = Join-Path $Kit ("_archive\" + (Get-Date -Format 'yyyy-MM-dd'))
$moved = 0
foreach ($name in $legacy.Keys) {
    $p = Join-Path $Kit $name
    if (-not (Test-Path -LiteralPath $p)) { continue }
    Write-Host ("  {0,-32} {1}" -f $name, $legacy[$name]) -ForegroundColor $(if ($Apply) { 'Green' } else { 'Yellow' })
    if ($Apply) {
        New-Item -ItemType Directory -Force $dest | Out-Null
        $to = Join-Path $dest $name
        New-Item -ItemType Directory -Force (Split-Path $to -Parent) | Out-Null
        Move-Item -LiteralPath $p -Destination $to                                # same drive: a rename, instant
        $moved++
    }
}
# The first toolkit's README described the VM/Slax tiers; replace it with a short pointer (old one goes to the archive).
$readme = Join-Path $Kit 'README.md'
if ((Test-Path $readme) -and ((Get-Content $readme -TotalCount 1) -match '^# Field toolkit')) {
    Write-Host ("  {0,-20} {1}" -f 'README.md', 'first toolkit README (a new short one replaces it)') -ForegroundColor $(if ($Apply) { 'Green' } else { 'Yellow' })
    if ($Apply) {
        New-Item -ItemType Directory -Force $dest | Out-Null
        Move-Item -LiteralPath $readme -Destination (Join-Path $dest 'README.md')
        $new = "# Open Cruise Control`n`nAsk in your own words; record a task once; it repeats it, earning trust as it goes.`n`n" +
               "- Start: Open-Cruise-Control.bat (Windows), .command (Mac), .sh (Linux)`n- Using it: START-HERE.txt`n" +
               "- For IT and security teams: IT-ADMIN.txt`n- Technical notes and history: openadapt/README.md`n"
        [IO.File]::WriteAllText($readme, $new, (New-Object Text.UTF8Encoding($false)))
        $moved++
    }
}
# ---- retired tools: big, and replaced by something else in the kit ------------------------------------------
. (Join-Path $Kit 'openadapt/platform.ps1')
$retired = [ordered]@{
    'tools\openhands'      = 'OpenHands Agent Canvas (replaced by Goose); includes its own Node.js and Python caches'
    'tools\llama'          = 'llama.cpp server for the big MoE model experiment (the fit table picks Ollama models now)'
    'tools\moe-server.ps1' = 'launcher for that llama.cpp experiment'
    'tools\openscad'       = 'OpenSCAD (part design uses CadQuery since v5.9: STEP files too, 18/18 in the bench)'
}
$userData = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.openhands'     # OpenHands' state, outside the kit
function Get-SizeMB($p) { if (Test-Path -LiteralPath $p -PathType Leaf) { [math]::Round((Get-Item -LiteralPath $p).Length / 1MB) } else { [math]::Round((Get-ChildItem -LiteralPath $p -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum / 1MB) } }
$found = @($retired.Keys | Where-Object { Test-Path -LiteralPath (Join-Path $Kit $_) })
if ($found -or (Test-Path -LiteralPath $userData)) {
    Write-Host "`nRetired tools$(if (-not $Tools) { ' (add -Tools to remove them)' }):"
    foreach ($k in $found) { Write-Host ("  {0,-22} {1,7} MB  {2}" -f $k, (Get-SizeMB (Join-Path $Kit $k)), $retired[$k]) -ForegroundColor Yellow }
    if (Test-Path -LiteralPath $userData) { Write-Host ("  {0,-22} {1,7} MB  {2}" -f '~\.openhands', (Get-SizeMB $userData), "OpenHands' settings and conversations on this PC") -ForegroundColor Yellow }
    # Microsoft 365 needs Node.js. If the only Node is the one inside OpenHands, keep OpenHands until there's another.
    $node = Find-KitExe 'node'
    $nodeOnlyInOh = (-not $node) -and (Test-Path (Join-Path $Kit 'tools\openhands\node\node.exe')) -and (Test-Path (Join-Path $Kit 'tools\ms365\node_modules'))
    if ($nodeOnlyInOh) { Write-Host "  Note: the Microsoft 365 connector uses the Node.js inside OpenHands. Run 'setup-platform.ps1 -Only node' first, or OpenHands is kept." -ForegroundColor Yellow }
    if ($Apply -and $Tools) {
        $ans = Read-Host "`nType DELETE to permanently remove the retired tools listed above"
        if ($ans -ceq 'DELETE') {
            $targets = @($found | ForEach-Object { Join-Path $Kit $_ })
            if ($nodeOnlyInOh) { $targets = @($targets | Where-Object { $_ -notlike '*openhands*' }) }
            if (Test-Path -LiteralPath $userData) { $targets += $userData }
            foreach ($t in $targets) {
                $full = (Resolve-Path -LiteralPath $t).Path
                # Guard: only the exact retired paths, never a drive root or the kit itself.
                $allowed = @($retired.Keys | ForEach-Object { (Join-Path $Kit $_).TrimEnd('\', '/') }) + @($userData)
                if ($allowed -notcontains $full.TrimEnd('\', '/') -or $full.Length -lt 8) { Write-Host "  skipped $full (not on the list)" -ForegroundColor Red; continue }
                if ((Get-KitPlatform).IsWindows -and (Test-Path -LiteralPath $full -PathType Container)) {
                    & cmd.exe /d /c "rd /s /q `"\\?\$full`""                   # much faster than Remove-Item for big trees
                } else { Remove-Item -LiteralPath $full -Recurse -Force }
                Write-Host "  removed $full" -ForegroundColor $(if (Test-Path -LiteralPath $full) { 'Red' } else { 'Green' })
            }
        } else { Write-Host '  Not removed.' }
    }
}
Write-Host "`nIn use and kept: tools\goose (agent), tools\cad (part design), tools\ms365 (Microsoft 365), tools\changedetection (page watching), tools\demo (game demo)," -ForegroundColor DarkGray
Write-Host "  Models you no longer use: 'ollama list', then 'ollama rm <name>'. ComfyUI (if you installed it for images) lives outside the kit: delete its folder yourself." -ForegroundColor DarkGray

$other = @(Get-ChildItem -LiteralPath $Kit -Force | Where-Object { $_.Name -notin $keep -and -not $legacy.Contains($_.Name) -and $_.Name -notlike '.*' })
if ($other) { Write-Host "`nLeft alone (not part of the kit - yours to decide):"; $other | ForEach-Object { Write-Host "  $($_.Name)" -ForegroundColor DarkGray } }
if (-not $Apply) { Write-Host "`nNothing moved yet. Run again with -Apply to move the items above into _archive\." }
elseif ($moved) { Write-Host "`nMoved $moved item(s) to $dest" -ForegroundColor Green } else { Write-Host "`nAlready tidy." -ForegroundColor Green }
