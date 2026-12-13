# OCC Library Import: a Playnite script extension (PowerShell, no DLL), installed by tools\playnite\playnite-import.ps1.
# On start it adds the games in ExtensionsData\occ-import\games.json that the library doesn't have yet (matched by
# name or by the program they play), with their play command, and attaches the cover, background and icon files next
# to it. Games already there only get missing artwork. Log: ExtensionsData\occ-import\import-log.txt.
# When one of Playnite's own library plugins (GOG, ...) has the same game folder, the plugin's entry wins: OCC does not
# add its own, and an entry OCC added earlier is removed after its play time, play count, last played and favorite are
# moved onto the plugin's entry. Only entries for games in games.json, with no plugin, are ever removed; the game's files
# are never touched. Each removal is written to ExtensionsData\occ-import\removed-duplicates.txt (enough to re-add it).
function OnApplicationStarted() {
    param($evnArgs)
    $data = Join-Path $PlayniteApi.Paths.ExtensionsDataPath 'occ-import'   # portable or installed Playnite alike
    $appliedFile = Join-Path $data 'art-applied.json'; $applied = @{}   # game id -> art tag already applied
    if (Test-Path $appliedFile) { foreach ($x in @(Get-Content $appliedFile -Raw | ConvertFrom-Json)) { if ($x.id) { $applied[[string]$x.id] = [string]$x.tag } } }
    $list = Join-Path $data 'games.json'
    if (-not (Test-Path $list)) { return }
    $lines = @("import $(Get-Date)")
    function Get-Dir($p) { if (-not $p) { return '' }; try { ([IO.Path]::GetFullPath([string]$p)).TrimEnd('\').ToLower() } catch { ([string]$p).TrimEnd('\').ToLower() } }
    $owned = @{}   # game folder -> a library plugin's entry for it
    foreach ($x in $PlayniteApi.Database.Games) { if ($x.PluginId -ne [Guid]::Empty -and $x.InstallDirectory) { $owned[(Get-Dir $x.InstallDirectory)] = $x } }
    $have = @{}; $haveExe = @{}   # a game already there is matched by name or by the program it plays
    foreach ($x in $PlayniteApi.Database.Games) {
        $have[$x.Name] = $x
        foreach ($act in @($x.GameActions)) { if ($act -and $act.Path) { $haveExe[$act.Path.ToLower() + '|' + [string]$act.Arguments] = $x } }   # same program with other arguments (e.g. +set fs_game) is another game
    }
    $items = Get-Content $list -Raw | ConvertFrom-Json   # PowerShell 5 hands back a JSON array as one object: foreach unrolls it
    foreach ($e in $items) {
        try {
            $plug = $owned[(Get-Dir $e.dir)]
            if ($plug) {
                $mine = @($PlayniteApi.Database.Games | Where-Object { $_.PluginId -eq [Guid]::Empty -and (Get-Dir $_.InstallDirectory) -eq (Get-Dir $e.dir) })
                foreach ($m in $mine) {
                    $plug.Playtime += $m.Playtime; $plug.PlayCount += $m.PlayCount
                    if ($m.LastActivity -and (-not $plug.LastActivity -or $m.LastActivity -gt $plug.LastActivity)) { $plug.LastActivity = $m.LastActivity }
                    if ($m.Favorite) { $plug.Favorite = $true }
                    $PlayniteApi.Database.Games.Update($plug)
                    $act = @($m.GameActions | Where-Object { $_ }) | Select-Object -First 1
                    Add-Content (Join-Path $data 'removed-duplicates.txt') ("$(Get-Date -Format s) | $($m.Name) | $($m.Id) | $($act.Path) $($act.Arguments) | folder $($m.InstallDirectory) | played $($m.Playtime) s, $($m.PlayCount) times | kept '$($plug.Name)' from its library plugin") -Encoding UTF8
                    $null = $PlayniteApi.Database.Games.Remove($m.Id)
                }
                $lines += "  $($e.name): $(if ($mine) { "duplicate removed ($($mine.Count)); " })Playnite's library plugin has it as '$($plug.Name)'"
                continue
            }
            $g = $have[$e.name]; if (-not $g -and $e.exe) { $g = $haveExe[([string]$e.exe).ToLower() + '|' + [string]$e.args] }; $added = $false
            if (-not $g) {
                $g = New-Object Playnite.SDK.Models.Game -ArgumentList ([string]$e.name)
                $g.InstallDirectory = $e.dir; $g.IsInstalled = $true
                $a = New-Object Playnite.SDK.Models.GameAction
                $a.Name = 'Play'; $a.Type = [Playnite.SDK.Models.GameActionType]::File; $a.IsPlayAction = $true
                $a.Path = $e.exe; $a.Arguments = $e.args; $a.WorkingDir = $e.workdir
                $g.GameActions = New-Object 'System.Collections.ObjectModel.ObservableCollection[Playnite.SDK.Models.GameAction]'
                $g.GameActions.Add($a)
                if ($e.description) { $g.Description = [string]$e.description }
                $null = $PlayniteApi.Database.Games.Add($g); $added = $true
            }
            $art = @()
            # art-ids.json can ask for new art with a tag: replaced once per tag, otherwise only missing art is filled
            $force = $e.artTag -and $applied[[string]$g.Id] -ne [string]$e.artTag
            $old = @()
            if ($e.cover -and ($force -or -not $g.CoverImage) -and (Test-Path $e.cover)) { $old += $g.CoverImage; $g.CoverImage = $PlayniteApi.Database.AddFile($e.cover, $g.Id); $art += 'cover' }
            if ($e.background -and ($force -or -not $g.BackgroundImage) -and (Test-Path $e.background)) { $old += $g.BackgroundImage; $g.BackgroundImage = $PlayniteApi.Database.AddFile($e.background, $g.Id); $art += 'background' }
            if ($e.icon -and ($force -or -not $g.Icon) -and (Test-Path $e.icon)) { $old += $g.Icon; $g.Icon = $PlayniteApi.Database.AddFile($e.icon, $g.Id); $art += 'icon' }
            if ($art) { $PlayniteApi.Database.Games.Update($g) }
            foreach ($o in $old) { if ($o) { try { $PlayniteApi.Database.RemoveFile($o) } catch { } } }   # the replaced images
            if ($force) { $applied[[string]$g.Id] = [string]$e.artTag; $art += "(new art $($e.artTag))" }
            $lines += "  $($e.name): $(if ($added) { 'added' } else { 'already there' })$(if ($art) { ', ' + ($art -join ', ') })"
        } catch { $lines += "  $($e.name): FAILED $($_.Exception.Message)" }
    }
    $applied.GetEnumerator() | ForEach-Object { [pscustomobject]@{ id = $_.Key; tag = $_.Value } } | ConvertTo-Json | Set-Content $appliedFile -Encoding UTF8
    $lines += "library now has $($PlayniteApi.Database.Games.Count) games"
    $lines | Set-Content (Join-Path $data 'import-log.txt') -Encoding UTF8
}
