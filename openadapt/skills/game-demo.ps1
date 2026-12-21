<#
  game-demo.ps1 - show what the kit can do with ordinary programs: it plays the classic Windows games live, with the
  mouse and keyboard. The strategies are the kit's own (demo\mines.py, klondike.py, skifree.py). How it sees:
  SkiFree from screen pictures alone; the bundled Minesweeper and Solitaire from the board their page reports
  (only what a player can see; face-down cards stay unknown).
    game-demo.ps1                       all three
    game-demo.ps1 -Game skifree         one of minesweeper, solitaire, skifree
    game-demo.ps1 -Speed 2              faster (1 = easy to follow on a projector)
    game-demo.ps1 -Game minesweeper -Level hard   Minesweeper at Expert (easy = Beginner, medium = Intermediate)
  Set up once: tools\demo\setup-demo.ps1 (SkiFree from its author, verified; Microsoft Minesweeper and Solitaire from
  the Store; Pillow for screen pictures). Stop at any time: Esc, or push the mouse into the top-left corner.

  Minesweeper and Solitaire: the kit's own classic versions (demo\games), played in a browser window with the real
  mouse. The Microsoft Store versions are opened once to take pictures of them; the screen reading for those is
  tuned from the pictures (logs\demo\captures), then they can be played too.
  SkiFree: the original program, steered from screen pictures alone, 30 times a second.
#>
param([string]$Game = 'all', [double]$Speed = 1.0, [int]$Seconds = 30, [string]$Level = 'intermediate')
# Minesweeper's level, in the words people use (seen 2026-12-21: "hard" had no way past Intermediate).
$Level = switch -Regex ("$Level".Trim().ToLower()) { '^(easy|beginner)$' { 'beginner' } '^(hard|expert|difficult)$' { 'expert' } default { 'intermediate' } }
$LevelName = @{ beginner = 'Beginner (9x9, 10 mines)'; intermediate = 'Intermediate (16x16, 40 mines)'; expert = 'Expert (30x16, 99 mines)' }[$Level]
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$Kit = Split-Path $Root -Parent
. (Join-Path $Root 'platform.ps1')
if (-not $Game) { $Game = 'all' }
$games = if ($Game -eq 'all') { @('minesweeper', 'solitaire', 'skifree') } else { @($Game) }
$p = Get-KitPlatform
$py = Get-KitPython
if (-not $py) { throw 'No kit Python. Run openadapt\setup-openadapt.ps1 (Windows) or setup-platform.ps1 -OpenAdapt first.' }
$demo = Join-Path $Root 'demo'
$logDir = Join-Path $Root 'logs/demo'
New-Item -ItemType Directory -Force $logDir | Out-Null
$env:PLAYWRIGHT_BROWSERS_PATH = Join-Path $Root 'browsers'
$speedArg = $Speed.ToString([Globalization.CultureInfo]::InvariantCulture)       # 1.5, never 1,5

function Invoke-Play([string[]]$PlayArgs) {
    $res = $null
    & { $ErrorActionPreference = 'Continue'; & $py -I (Join-Path $demo 'play.py') @PlayArgs --speed $speedArg 2>&1 } | ForEach-Object {
        $line = "$_"
        if ($line -like 'RESULT *') { $res = $line.Substring(7) | ConvertFrom-Json } elseif ($line.Trim()) { Write-Host "    $line" -ForegroundColor DarkGray }
    }
    if (-not $res) { $res = [pscustomobject]@{ result = 'failed'; note = 'the player stopped without a result' } }
    $res
}
function Get-StoreApp([string]$Like) {
    if (-not $p.IsWindows) { return $null }
    try { Get-StartApps | Where-Object { $_.AppID -like $Like } | Select-Object -First 1 } catch { $null }
}
function Save-StorePictures([string]$Name, $App, [string]$Title) {
    $dir = Join-Path $logDir "captures/$Name"
    if (Test-Path (Join-Path $dir '*.png')) { return "pictures of the Store version are in logs\demo\captures\$Name (waiting to be tuned)" }
    Write-Host "  Opening Microsoft's $($App.Name) for a few seconds to take pictures of it (to teach the screen reading), then closing it ..." -ForegroundColor Gray
    $r = Invoke-Play @('capture', '--aumid', $App.AppID, '--title', $Title, '--out', $dir)
    if ($r.result -eq 'captured') { return "took $(@($r.shots).Count) pictures of the Store version: logs\demo\captures\$Name" }
    "couldn't photograph the Store version: $($r.note)"
}

Write-Host ''
Write-Host '  OPEN CRUISE CONTROL - GAME DEMO' -ForegroundColor Cyan
Write-Host '  It reads each game, decides, and uses the mouse and keyboard like a person. SkiFree: from screen pictures alone.' -ForegroundColor Cyan
Write-Host '  To stop: press Esc, or push the mouse into the top-left corner of the screen.' -ForegroundColor Yellow
Write-Host ''
$rows = @()
foreach ($g in $games) {
    $t0 = Get-Date
    switch ($g) {
        'minesweeper' {
            Write-Host '>> Minesweeper: opens every square the numbers prove is safe and flags the mines; guesses only when it must.' -ForegroundColor White
            $extra = ''
            $app = Get-StoreApp 'Microsoft.MicrosoftMinesweeper_*'
            if ($app) { $extra = Save-StorePictures 'minesweeper' $app 'Minesweeper' }
            Write-Host "  Playing the kit's own classic Minesweeper in a browser window (it runs from this computer, not online)." -ForegroundColor Gray
            $r = Invoke-Play @('minesweeper', '--level', $Level)
            $line = switch ($r.result) { 'won' { "won $LevelName in $($r.seconds)s: $($r.clicks) clicks, $($r.guesses) forced guess(es), try $($r.tries)" } default { "$($r.result): $($r.note)" } }
        }
        'solitaire' {
            Write-Host '>> Solitaire: a whole game of Klondike, dragging cards like a person; safe moves up first, then uncover hidden cards.' -ForegroundColor White
            $extra = ''
            $app = Get-StoreApp 'Microsoft.MicrosoftSolitaireCollection_*'
            if ($app) { $extra = Save-StorePictures 'solitaire' $app 'Solitaire' }
            Write-Host "  Playing the kit's own classic Solitaire in a browser window (it runs from this computer, not online)." -ForegroundColor Gray
            $r = Invoke-Play @('solitaire')
            $line = switch ($r.result) { 'won' { "won deal $($r.deal) in $($r.moves) moves, $($r.seconds)s" } default { "$($r.result) after $($r.moves) moves: $($r.note)" } }
        }
        'skifree' {
            Write-Host ">> SkiFree: the original 1991 game. It finds the skier on screen and steers around trees and rocks for $Seconds seconds." -ForegroundColor White
            $extra = ''
            if (-not $p.IsWindows) { $r = [pscustomobject]@{ result = 'skipped' }; $line = 'skipped: SkiFree is a Windows program'; break }
            $exe = Get-ChildItem (Join-Path (Get-KitBinDir) 'skifree') -Recurse -Filter 'ski32.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $exe) { $r = [pscustomobject]@{ result = 'skipped' }; $line = 'skipped: not installed yet (tools\demo\setup-demo.ps1)'; break }
            $r = Invoke-Play @('skifree', '--exe', $exe.FullName, '--seconds', $Seconds)
            $line = switch ($r.result) { 'done' { "skied $($r.seconds)s: steered around $($r.dodges) obstacle(s), $($r.crashes) crash(es). $(if ($r.note -notlike 'skier found') { $r.note })" } default { "$($r.result): $($r.note)" } }
        }
        default { throw "Unknown game '$g' (minesweeper, solitaire, skifree)" }
    }
    $color = if ($r.result -in 'won', 'done') { 'Green' } elseif ($r.result -in 'stopped', 'skipped', 'stuck') { 'Yellow' } else { 'Red' }
    Write-Host "   $line" -ForegroundColor $color
    if ($extra) { Write-Host "   $extra" -ForegroundColor DarkGray }
    $rows += [pscustomobject]@{ Game = $g; Result = $r.result; Line = $line }
    ([ordered]@{ time = (Get-Date).ToString('o'); game = $g; result = $r; seconds = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1) } |
        ConvertTo-Json -Compress -Depth 5) | Add-Content -Encoding UTF8 (Join-Path $logDir 'results.jsonl')
    if ($r.result -eq 'stopped') { Write-Host '  Stopped by you; the rest of the demo is skipped.' -ForegroundColor Yellow; break }
    Write-Host ''
}
Write-Host '  Demo summary' -ForegroundColor Cyan
$rows | ForEach-Object { Write-Host ("   {0,-12} {1}" -f $_.Game, $_.Line) }
if (@($rows | Where-Object { $_.Result -eq 'failed' }).Count) { exit 1 }
