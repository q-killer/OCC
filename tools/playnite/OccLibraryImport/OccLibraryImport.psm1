# OCC Library Import: a Playnite script extension (PowerShell, no DLL), installed by tools\playnite\playnite-import.ps1.
# On start it adds the games in ExtensionsData\occ-import\games.json that the library doesn't have yet (matched by
# name or by the program they play), with their play command, and attaches the cover, background and icon files next
# to it. Games already there only get missing artwork. Log: ExtensionsData\occ-import\import-log.txt.
function OnApplicationStarted() {
    param($evnArgs)
    $data = Join-Path $PlayniteApi.Paths.ExtensionsDataPath 'occ-import'   # portable or installed Playnite alike
    $list = Join-Path $data 'games.json'
    if (-not (Test-Path $list)) { return }
    $lines = @("import $(Get-Date)")
    $have = @{}; $haveExe = @{}   # a game already there is matched by name or by the program it plays
    foreach ($x in $PlayniteApi.Database.Games) {
        $have[$x.Name] = $x
        foreach ($act in @($x.GameActions)) { if ($act -and $act.Path) { $haveExe[$act.Path.ToLower()] = $x } }
    }
    $items = Get-Content $list -Raw | ConvertFrom-Json   # PowerShell 5 hands back a JSON array as one object: foreach unrolls it
    foreach ($e in $items) {
        try {
            $g = $have[$e.name]; if (-not $g -and $e.exe) { $g = $haveExe[([string]$e.exe).ToLower()] }; $added = $false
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
            if ($e.cover -and -not $g.CoverImage -and (Test-Path $e.cover)) { $g.CoverImage = $PlayniteApi.Database.AddFile($e.cover, $g.Id); $art += 'cover' }
            if ($e.background -and -not $g.BackgroundImage -and (Test-Path $e.background)) { $g.BackgroundImage = $PlayniteApi.Database.AddFile($e.background, $g.Id); $art += 'background' }
            if ($e.icon -and -not $g.Icon -and (Test-Path $e.icon)) { $g.Icon = $PlayniteApi.Database.AddFile($e.icon, $g.Id); $art += 'icon' }
            if ($art) { $PlayniteApi.Database.Games.Update($g) }
            $lines += "  $($e.name): $(if ($added) { 'added' } else { 'already there' })$(if ($art) { ', ' + ($art -join ', ') })"
        } catch { $lines += "  $($e.name): FAILED $($_.Exception.Message)" }
    }
    $lines += "library now has $($PlayniteApi.Database.Games.Count) games"
    $lines | Set-Content (Join-Path $data 'import-log.txt') -Encoding UTF8
}
