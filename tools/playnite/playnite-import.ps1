<#
  playnite-import.ps1 - put this PC's games into Playnite, with box art, without Playnite's library plugins. No admin.
    & "$env:OCC_KIT\tools\playnite\playnite-import.ps1"                 find, fetch art, import, restart Playnite
    ... -Roots 'D:\Games','E:\GOG'                                       where installed games live (defaults below)
    ... -NoRestart                                                       stage only; Playnite imports on its next start
  Why: Windows' app control (Smart App Control) can refuse Playnite's GOG/IGDB/itch plugin DLLs, leaving an empty
  library. This uses a Playnite *script* extension (PowerShell, OccLibraryImport\) instead of a DLL.
  How: (1) games = Desktop and Start-menu shortcuts whose target is under a game folder (uninstallers, manuals,
  editors and settings are skipped); a shortcut named after its .exe takes its game folder's name. (2) GOG id from the
  game's goggame-*.info, else GOG's public catalog by title, used only on a close title match (no wrong art).
  (3) cover, background and icon from GOG's public API; for games GOG doesn't sell, from GOG's games database (the one
  GOG Galaxy uses) by the Steam or database id in art-ids.json. (4) games.json + art go to <Playnite data>\ExtensionsData\
  occ-import; the extension adds games the library lacks and fills missing art when Playnite starts. Re-running is safe:
  existing games are matched by name and only get missing art. Report: logs\playnite-import.txt.
#>
param(
    [string[]]$Roots = @('C:\GOG Games', "${env:ProgramFiles(x86)}\GOG Galaxy\Games", "${env:ProgramFiles(x86)}\GOG.com",
                         "$env:USERPROFILE\Games", 'D:\Games', 'D:\GOG Games'),
    [string]$Playnite = (Join-Path $env:LOCALAPPDATA 'Playnite'),
    [switch]$NoRestart
)
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$Kit = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$report = Join-Path $Kit 'logs\playnite-import.txt'; New-Item -ItemType Directory -Force (Split-Path $report) | Out-Null
$log = [Collections.Generic.List[string]]::new(); $log.Add("playnite-import $(Get-Date)")
function Say([string]$m) { Write-Host $m; $log.Add($m) }

$exe = Join-Path $Playnite 'Playnite.DesktopApp.exe'
if (-not (Test-Path $exe)) { throw "Playnite is not at $Playnite (give -Playnite <its folder>)." }
# portable Playnite keeps its data next to it; the installed one in %APPDATA%\Playnite
$data = if (Test-Path (Join-Path $Playnite 'library')) { $Playnite } else { Join-Path $env:APPDATA 'Playnite' }
$stage = Join-Path $data 'ExtensionsData\occ-import'; New-Item -ItemType Directory -Force "$stage\art" | Out-Null
Get-ChildItem "$stage\art" -File -ErrorAction SilentlyContinue | Remove-Item -Force   # art from an earlier run

# ---- 1. games from shortcuts ----------------------------------------------------------------------------------------
$roots = @($Roots | Where-Object { $_ -and (Test-Path $_) } | ForEach-Object { (Resolve-Path $_).Path.TrimEnd('\') })
Say "game folders: $($roots -join ', ')"
$skip = 'uninstall|manual|readme|support|settings|setup|config|editor|graphic mode|widescreen|website|forum|building architect|multiplayer'
$sh = New-Object -ComObject WScript.Shell
$places = 'Desktop', 'CommonDesktopDirectory', 'Programs', 'CommonPrograms' | ForEach-Object { [Environment]::GetFolderPath($_) }
$games = [ordered]@{}
foreach ($pl in $places) {
    foreach ($lnk in Get-ChildItem $pl -Recurse -Filter *.lnk -ErrorAction SilentlyContinue) {
        $l = $sh.CreateShortcut($lnk.FullName); $t = $l.TargetPath
        $root = $roots | Where-Object { $t -and $t.StartsWith($_ + '\', [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
        if (-not $root -or $lnk.BaseName -match $skip -or $t -notmatch '\.exe$') { continue }
        $first = (($t.Substring($root.Length + 1)) -split '\\')[0]
        $dir = if ($first -eq (Split-Path $t -Leaf)) { $root } else { Join-Path $root $first }   # the .exe may sit right in the root
        $name = $lnk.BaseName -replace '\s*-\s*Shortcut$', ''
        if ($name -match '\.exe$|_game$|^[\w.]+_\w+$') { $name = ((Split-Path $dir -Leaf) -replace '[._]+', ' ').Trim() }   # "Conviction_game.exe - Shortcut"
        if ($games.Contains($name)) { continue }
        $info = Get-ChildItem $dir -Filter 'goggame-*.info' -ErrorAction SilentlyContinue | Select-Object -First 1
        $id = if ($info) { try { (Get-Content $info.FullName -Raw | ConvertFrom-Json).gameId } catch { $null } }
        $games[$name] = [ordered]@{ name = $name; exe = $t; args = $l.Arguments; dir = $dir; gogId = $id
                                    workdir = $(if ($l.WorkingDirectory) { $l.WorkingDirectory } else { Split-Path $t }) }
    }
}
Say "games found: $($games.Count)"

# ---- 2-3. GOG ids and art -------------------------------------------------------------------------------------------
function Get-Words([string]$t) { @(($t.ToLower() -replace '[^a-z0-9 ]+', ' ' -split ' ') | Where-Object { $_ -and $_ -notin 'the', 'tom', 'clancy', 'clancys', 's', 'of', 'a' }) }
function Get-Similarity($a, $b) {   # 1 = same words; a title with at most two extra words (not a sequel number) scores 0.8-0.9
    $x = Get-Words $a; $y = Get-Words $b; if (-not $x -or -not $y) { return 0 }
    $common = @($x | Where-Object { $_ -in $y }).Count; $extra = @($y | Where-Object { $_ -notin $x })
    if ($common -eq $x.Count -and $extra.Count -le 2 -and -not ($extra -match '^\d+$|^[ivx]+$')) { return [math]::Max(0.8, 1 - 0.1 * $extra.Count) }
    [math]::Min($common / $x.Count, @($y | Where-Object { $_ -in $x }).Count / $y.Count)
}
function Get-Json($u) { try { Invoke-RestMethod $u -TimeoutSec 20 -Headers @{ 'User-Agent' = 'OpenCruiseControl' } } catch { $null } }
function Get-Art($url, $file) {
    if (-not $url) { return $null }
    if ($url -like '//*') { $url = "https:$url" }
    $url = $url -replace '\{formatter\}', '' -replace '\{ext\}', 'jpg'
    $p = Join-Path "$stage\art" $file
    try { Invoke-WebRequest $url -OutFile $p -TimeoutSec 30 -UseBasicParsing -Headers @{ 'User-Agent' = 'OpenCruiseControl' }; if ((Get-Item $p).Length -gt 2000) { return $p } } catch { }
    Remove-Item $p -ErrorAction SilentlyContinue; $null
}
$artIds = @{}   # games GOG doesn't sell: their id in GOG's games database
$af = Join-Path $PSScriptRoot 'art-ids.json'
if (Test-Path $af) { (Get-Content $af -Raw | ConvertFrom-Json).PSObject.Properties | Where-Object { $_.Name -notlike '_*' } | ForEach-Object { $artIds[($_.Name.ToLower() -replace '[^a-z0-9]', '')] = $_.Value } }   # letters and digits only: "Clancy's" = "Clancys"
foreach ($g in $games.Values) {
    $id = $g.gogId
    $ref = $artIds[($g.name.ToLower() -replace '[^a-z0-9]', '')]   # an id given in art-ids.json beats a title search
    if (-not $id) {   # same game on another engine (e.g. "The Ultimate DOOM (UZDoom)") borrows the original's id
        $base = ($g.name -replace '\s*\(.*\)\s*$', '').Trim()
        $twin = $games.Values | Where-Object { $_.gogId -and $_.name -eq $base } | Select-Object -First 1
        if ($twin) { $id = $twin.gogId }
    }
    if (-not $id -and -not $ref) {
        $c = Get-Json ('https://catalog.gog.com/v1/catalog?limit=20&productType=in:game,pack&query=like:' + [uri]::EscapeDataString($g.name))
        $best = $null; $score = 0
        foreach ($pr in @($c.products)) { $s = Get-Similarity $g.name $pr.title; if ($s -gt $score) { $best = $pr; $score = $s } }
        if ($best -and $score -ge 0.75) { $id = $best.id; Say "  $($g.name): catalog match '$($best.title)'" }
    }
    if (-not $id -and $ref -and $ref -isnot [string]) {   # image URLs given directly; a missing background uses the cover
        $safe = $g.name -replace '[^\w]+', '_'
        $g.cover = Get-Art $ref.cover "$safe-cover.jpg"
        $g.background = Get-Art $(if ($ref.background) { $ref.background } else { $ref.cover }) "$safe-bg.jpg"
        if ($ref.icon) { $g.icon = Get-Art $ref.icon "$safe-icon.png" }
        if ($ref.tag) { $g.artTag = [string]$ref.tag }   # a new tag makes Playnite replace this game's art once
        if (-not $g.background -and $ref.background) { $g.background = Get-Art $ref.cover "$safe-bg.jpg" }
        Say "  $($g.name): art from art-ids.json cover=$([bool]$g.cover) background=$([bool]$g.background)"
        continue
    }
    if (-not $id -and $ref -match '^(steam|gamesdb):(\d+)$') {
        $u = if ($Matches[1] -eq 'steam') { "https://gamesdb.gog.com/platforms/steam/external_releases/$($Matches[2])" } else { "https://gamesdb.gog.com/games/$($Matches[2])" }
        $gd = Get-Json $u; $gm = if ($gd.game) { $gd.game } else { $gd }
        $safe = $g.name -replace '[^\w]+', '_'
        $g.cover = Get-Art $gm.vertical_cover.url_format "$safe-cover.jpg"
        $g.background = Get-Art $gm.background.url_format "$safe-bg.jpg"
        $g.icon = Get-Art $gm.square_icon.url_format "$safe-icon.png"
        Say "  $($g.name): GOG games database ($ref) cover=$([bool]$g.cover) background=$([bool]$g.background) icon=$([bool]$g.icon)"
        continue
    }
    if (-not $id) { Say "  $($g.name): no close match in GOG's catalog, no art"; continue }
    $safe = $g.name -replace '[^\w]+', '_'
    $v2 = Get-Json "https://api.gog.com/v2/games/$id"; $p1 = Get-Json "https://api.gog.com/products/${id}?expand=description"
    $g.cover = Get-Art $v2._links.boxArtImage.href "$safe-cover.jpg"
    $g.background = Get-Art $(if ($v2._links.galaxyBackgroundImage.href) { $v2._links.galaxyBackgroundImage.href } else { $p1.images.background }) "$safe-bg.jpg"
    $g.icon = Get-Art $(if ($v2._links.squareIcon.href) { $v2._links.squareIcon.href } else { $p1.images.icon }) "$safe-icon.png"
    if ($p1.description.lead) { $g.description = $p1.description.lead }
    Say "  $($g.name): cover=$([bool]$g.cover) background=$([bool]$g.background) icon=$([bool]$g.icon)"
}
ConvertTo-Json -InputObject @($games.Values) -Depth 4 | Set-Content "$stage\games.json" -Encoding UTF8

# ---- 4. the script extension, then Playnite --------------------------------------------------------------------------
$ext = Join-Path $data 'Extensions\OCC_LibraryImport'; New-Item -ItemType Directory -Force $ext | Out-Null
Copy-Item (Join-Path $PSScriptRoot 'OccLibraryImport\*') $ext -Force
Say "extension: $ext"
$imp = Join-Path $stage 'import-log.txt'; Remove-Item $imp -ErrorAction SilentlyContinue
if (-not $NoRestart) {
    $p = Get-Process Playnite.DesktopApp -ErrorAction SilentlyContinue
    if ($p) { $p | ForEach-Object { $null = $_.CloseMainWindow() }
              for ($i = 0; $i -lt 20 -and (Get-Process Playnite.DesktopApp -ErrorAction SilentlyContinue); $i++) { Start-Sleep 1 }
              if (Get-Process Playnite.DesktopApp -ErrorAction SilentlyContinue) { Stop-Process -Name Playnite.DesktopApp -Force }
              # Playnite refuses to start while the old copy is still closing ("another instance is running")
              for ($i = 0; $i -lt 30 -and (Get-Process Playnite.DesktopApp -ErrorAction SilentlyContinue); $i++) { Start-Sleep 1 } }
    Start-Process $exe
    for ($i = 0; $i -lt 120 -and -not (Test-Path $imp); $i++) { Start-Sleep 1 }
    if (Test-Path $imp) { Get-Content $imp | ForEach-Object { Say $_ } } else { Say 'Playnite did not report an import within 2 minutes (is the extension enabled in Add-ons?).' }
} else { Say 'Staged. Playnite imports on its next start.' }
$log | Set-Content $report -Encoding UTF8
