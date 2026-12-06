<#
  game-survey.ps1 - which games are installed, from which store, and which mod tools are already in them. Read-only, no admin.
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\game-survey.ps1        (or double-click game-survey.bat)
  Looks at: Steam (every library), Epic, GOG, Ubisoft, EA / Battle.net / Riot / others (installed-programs list),
            Xbox app (XboxGames folders), Minecraft. In each game folder it notes known mod loaders (SKSE, BepInEx,
            MelonLoader, ReShade, ENB, Special K, SMAPI, Script Hook, ...).
  Report: logs\games.txt (to read) and logs\games.json (for the kit).
#>
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$Kit = Split-Path $PSScriptRoot -Parent
$Logs = Join-Path $Kit 'logs'
New-Item -ItemType Directory -Force $Logs | Out-Null
$games = New-Object System.Collections.Generic.List[object]
$seen = @{}
function Add-Game([string]$store, [string]$name, [string]$dir, [string]$id, [double]$gb) {
    if (-not $name) { return }
    $key = ($name -replace '[^a-z0-9]', '').ToLower()
    if ($seen.ContainsKey($key)) { return }
    $seen[$key] = $true
    $games.Add([ordered]@{ store = $store; name = $name; id = $id; dir = $dir; gb = [math]::Round($gb, 1); mods = @() })
}
function Get-Reg([string]$path, [string]$name) { try { (Get-ItemProperty -Path $path -Name $name -ErrorAction Stop).$name } catch { $null } }

# ---- Steam ---------------------------------------------------------------------------------------------
$steam = Get-Reg 'HKCU:\Software\Valve\Steam' 'SteamPath'
if (-not $steam) { $steam = Get-Reg 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam' 'InstallPath' }
$skip = 'Steamworks Common Redistributables|^Proton|Steam Linux Runtime|SteamVR|Steam Audio|DirectX|Visual C\+\+|Dedicated Server|SDK$'
if ($steam) {
    $steam = $steam -replace '/', '\'
    $libs = @($steam)
    $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
    if (Test-Path $vdf) {
        foreach ($m in [regex]::Matches((Get-Content $vdf -Raw), '"path"\s+"([^"]+)"')) { $libs += ($m.Groups[1].Value -replace '\\\\', '\') }
    }
    foreach ($lib in ($libs | Select-Object -Unique)) {
        foreach ($acf in Get-ChildItem (Join-Path $lib 'steamapps') -Filter 'appmanifest_*.acf' -ErrorAction SilentlyContinue) {
            $t = Get-Content $acf.FullName -Raw
            $name = [regex]::Match($t, '"name"\s+"([^"]+)"').Groups[1].Value
            if ($name -match $skip) { continue }
            $dir = Join-Path $lib ('steamapps\common\' + [regex]::Match($t, '"installdir"\s+"([^"]+)"').Groups[1].Value)
            $sz = [regex]::Match($t, '"SizeOnDisk"\s+"(\d+)"').Groups[1].Value
            $size = if ($sz) { [double]$sz / 1GB } else { 0 }
            Add-Game 'Steam' $name $dir ([regex]::Match($t, '"appid"\s+"(\d+)"').Groups[1].Value) $size
        }
    }
}

# ---- Epic ----------------------------------------------------------------------------------------------
foreach ($f in Get-ChildItem "$env:ProgramData\Epic\EpicGamesLauncher\Data\Manifests" -Filter '*.item' -ErrorAction SilentlyContinue) {
    try {
        $j = Get-Content $f.FullName -Raw | ConvertFrom-Json
        if ($j.bIsApplication -eq $false -or $j.DisplayName -match 'Unreal Engine|Epic Online Services') { continue }
        Add-Game 'Epic' $j.DisplayName $j.InstallLocation $j.AppName ([double]$j.InstallSize / 1GB)
    } catch { }
}

# ---- GOG -----------------------------------------------------------------------------------------------
foreach ($k in Get-ChildItem 'HKLM:\SOFTWARE\WOW6432Node\GOG.com\Games' -ErrorAction SilentlyContinue) {
    Add-Game 'GOG' (Get-Reg $k.PSPath 'gameName') (Get-Reg $k.PSPath 'path') (Get-Reg $k.PSPath 'gameID') 0
}

# ---- Ubisoft -------------------------------------------------------------------------------------------
foreach ($k in Get-ChildItem 'HKLM:\SOFTWARE\WOW6432Node\Ubisoft\Launcher\Installs' -ErrorAction SilentlyContinue) {
    $dir = Get-Reg $k.PSPath 'InstallDir'
    if ($dir) { Add-Game 'Ubisoft' (Split-Path ($dir.TrimEnd('/', '\')) -Leaf) ($dir -replace '/', '\') $k.PSChildName 0 }
}

# ---- installed-programs list: EA, Battle.net, Riot, Rockstar, and anything else that looks like a game ---
$pubs = 'Electronic Arts|EA Games|Blizzard|Riot Games|Rockstar|Bethesda|CD PROJEKT|Mojang|Square Enix|Bandai|Capcom|SEGA|Paradox|2K|Activision|Ubisoft|Hoyoverse|miHoYo|Wargaming|Valve|Epic Games|Gaijin|Grinding Gear|Digital Extremes|Bungie|Respawn|Krafton|Larian|FromSoftware|Warner Bros'
$notGame = 'Launcher|Redistributable|Runtime|Anti-?Cheat|EasyAntiCheat|BattlEye|Origin$|^EA app|Battle\.net$|Uplay|Ubisoft Connect|Overlay|Helper|Update|Steam$|Epic Games Launcher|Social Club'
$uninst = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
foreach ($root in $uninst) {
    foreach ($k in Get-ChildItem $root -ErrorAction SilentlyContinue) {
        $p = Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue
        if (-not $p.DisplayName -or $p.SystemComponent -eq 1) { continue }
        if ($k.PSChildName -match '^Steam App \d+$' -or $p.DisplayName -match $notGame) { continue }
        if ([string]$p.Publisher -match $pubs -or [string]$p.InstallLocation -match '\\(Games|EA Games|Riot Games|Rockstar Games)\\') {
            Add-Game 'Installed programs' $p.DisplayName ([string]$p.InstallLocation) ([string]$p.Publisher) ([double]$p.EstimatedSize / 1MB)
        }
    }
}

# ---- Xbox app (Game Pass / Microsoft Store PC games) -------------------------------------------------------
foreach ($drv in Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue) {
    foreach ($g in Get-ChildItem (Join-Path $drv.Root 'XboxGames') -Directory -ErrorAction SilentlyContinue) {
        if ($g.Name -notin 'GameSave', '.GamingRoot') { Add-Game 'Xbox app' $g.Name $g.FullName '' 0 }
    }
}

# ---- Minecraft -----------------------------------------------------------------------------------------
if (Test-Path "$env:APPDATA\.minecraft") { Add-Game 'Minecraft Java' 'Minecraft: Java Edition' "$env:APPDATA\.minecraft" '' 0 }
foreach ($l in 'PrismLauncher', 'CurseForge', 'ModrinthApp', '.tlauncher') { if (Test-Path "$env:APPDATA\$l") { Add-Game 'Minecraft launcher' "Minecraft ($l)" "$env:APPDATA\$l" '' 0 } }

# ---- mod loaders and tools already in each game folder (names only; nothing is opened or run) ------------------
$markers = [ordered]@{
    'skse64_loader.exe' = 'SKSE'; 'f4se_loader.exe' = 'F4SE'; 'sfse_loader.exe' = 'SFSE'; 'obse64_loader.exe' = 'OBSE'
    'BepInEx' = 'BepInEx'; 'MelonLoader' = 'MelonLoader'; 'StardewModdingAPI.exe' = 'SMAPI'; 'ScriptHookV.dll' = 'Script Hook V'
    'dinput8.dll' = 'dinput8 loader (ASI/Script Hook/etc.)'; 'd3d11.dll' = 'd3d11 hook (ENB/ReShade?)'; 'dxgi.dll' = 'dxgi hook (ReShade/Special K/DLSS swap?)'
    'reshade-shaders' = 'ReShade'; 'ReShade.ini' = 'ReShade'; 'enbseries.ini' = 'ENB'; 'SpecialK64.dll' = 'Special K'
    'winhttp.dll' = 'winhttp hook (BepInEx?)'; 'version.dll' = 'version.dll hook (mod loader?)'; 'mods' = 'mods folder'
    'nvngx_dlss.dll' = 'DLSS'; 'libxess.dll' = 'XeSS'; 'amd_fidelityfx_dx12.dll' = 'FSR 3'
}
foreach ($g in $games) {
    if (-not $g.dir -or -not (Test-Path $g.dir)) { continue }
    $names = @{}
    foreach ($e in Get-ChildItem $g.dir -Force -ErrorAction SilentlyContinue) { $names[$e.Name.ToLower()] = $true }
    # also one level down (Binaries\Win64, bin\x64 ...) for the upscaler DLLs
    foreach ($sub in 'bin', 'bin\x64', 'Binaries\Win64', 'x64') {
        foreach ($e in Get-ChildItem (Join-Path $g.dir $sub) -Force -ErrorAction SilentlyContinue) { $names[$e.Name.ToLower()] = $true }
    }
    foreach ($m in $markers.Keys) { if ($names.ContainsKey($m.ToLower()) -and $markers[$m] -notin $g.mods) { $g.mods += $markers[$m] } }
}

# ---- mod managers on this PC ---------------------------------------------------------------------------
$managers = @()
foreach ($c in @(@('Vortex', "$env:ProgramFiles\Black Tree Gaming Ltd\Vortex"), @('Mod Organizer 2', "$env:LOCALAPPDATA\ModOrganizer"),
                 @('r2modman', "$env:APPDATA\r2modmanPlus-local"), @('Thunderstore Mod Manager', "$env:APPDATA\Thunderstore Mod Manager"),
                 @('CurseForge', "$env:APPDATA\CurseForge"), @('Nexus Mods app', "$env:LOCALAPPDATA\NexusMods.App"))) {
    if (Test-Path $c[1]) { $managers += $c[0] }
}

# ---- GPU (decides DLSS / FSR / XeSS options) ----------------------------------------------------------------
$gpu = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object { $_.Name }) -join '; '

# ---- report ----------------------------------------------------------------------------------------------
$list = @($games | Sort-Object { $_.store }, { $_.name })
$out = [ordered]@{ when = (Get-Date).ToString('s'); pc = $env:COMPUTERNAME; gpu = $gpu; managers = $managers; games = $list }
[IO.File]::WriteAllText((Join-Path $Logs 'games.json'), ($out | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
$lines = @("Games on $env:COMPUTERNAME $((Get-Date).ToString('yyyy-MM-dd HH:mm')) - $($list.Count) found", "GPU: $gpu",
           "Mod managers: $(if ($managers) { $managers -join ', ' } else { 'none' })", '')
foreach ($g in $list) {
    $size = if ($g.gb -gt 0) { "$($g.gb) GB" } else { '' }
    $lines += ('{0,-20} {1,-48} {2,8}' -f $g.store, $g.name, $size)
    $lines += "                     $($g.dir)"
    if ($g.mods) { $lines += "                     already has: $($g.mods -join ', ')" }
}
$lines += '', 'Read-only: nothing was installed, changed or run.'
[IO.File]::WriteAllLines((Join-Path $Logs 'games.txt'), $lines)
$lines | ForEach-Object { Write-Host $_ }
