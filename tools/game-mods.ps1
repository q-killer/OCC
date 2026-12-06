<#
  game-mods.ps1 - install well-known fixes for three GOG classics (Mafia, SimCity 3000 Unlimited, The Ultimate DOOM), with backups and a launch test. No admin.
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\game-mods.ps1             install + test   (game-mods.bat)
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\game-mods.ps1 -Restore    put every original file back and remove what was added

    Mafia                   ThirteenAG Widescreen Fix (github.com/ThirteenAG/WidescreenFixesPack, release "mafia")
    SimCity 3000 Unlimited  GOG's official widescreen SC3U.exe (support.gog.com article 360018687573), or if that can't be
                            fetched, the community widescreen patch (two resolution checks bypassed), plus a desktop shortcut
    The Ultimate DOOM       UZDoom, latest release (github.com/UZDoom/UZDoom), in %USERPROFILE%\Games\UZDoom, plus a desktop shortcut.
                            The GOG game folder is not touched.

  Every file that would be overwritten is copied first to backups\game-mods\<game>\, and every added file is listed in
  backups\game-mods\manifest.json, so -Restore undoes all of it. Downloads land in downloads\game-mods\ (kept for audit).
  Log: logs\game-mods.txt
#>
param([switch]$Restore, [switch]$NoTest, [ValidateSet('', 'Mafia', 'SimCity', 'Doom')][string]$Only = '')
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$UA = 'Mozilla/5.0 (OCC game-mods)'
$Kit = Split-Path $PSScriptRoot -Parent
$Logs = Join-Path $Kit 'logs'; $Dl = Join-Path $Kit 'downloads\game-mods'; $Bk = Join-Path $Kit 'backups\game-mods'
New-Item -ItemType Directory -Force $Logs, $Dl, $Bk | Out-Null
$LogFile = Join-Path $Logs 'game-mods.txt'
function Say([string]$m) { Write-Host $m; Add-Content -Path $LogFile -Value $m }
$ManifestPath = Join-Path $Bk 'manifest.json'
$manifest = @()
if (Test-Path $ManifestPath) { $manifest = @(Get-Content $ManifestPath -Raw | ConvertFrom-Json) }
function Save-Manifest { [IO.File]::WriteAllText($ManifestPath, (ConvertTo-Json @($manifest) -Depth 4), (New-Object Text.UTF8Encoding($false))) }

# ---- restore -------------------------------------------------------------------------------------------
if ($Restore) {
    Say "== Restore $((Get-Date).ToString('yyyy-MM-dd HH:mm'))"
    foreach ($e in @($manifest)[($manifest.Count - 1)..0]) {
        try {
            if ($e.path -like 'reg:*') {
                Remove-ItemProperty 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers' -Name $e.path.Substring(4) -ErrorAction SilentlyContinue
                Say "  removed  compatibility setting for $($e.path.Substring(4))"
            }
            elseif ($e.backup) { Copy-Item -LiteralPath $e.backup -Destination $e.path -Force; Say "  restored $($e.path)" }
            elseif (Test-Path -LiteralPath $e.path) { Remove-Item -LiteralPath $e.path -Recurse -Force; Say "  removed  $($e.path)" }
        } catch { Say "  FAILED   $($e.path): $($_.Exception.Message)" }
    }
    Remove-Item $ManifestPath -Force -ErrorAction SilentlyContinue
    Say 'Done. Everything the installer changed has been put back.'
    return
}

# ---- helpers -------------------------------------------------------------------------------------------
function Get-File([string]$url, [string]$name) {
    $out = Join-Path $Dl $name
    Invoke-WebRequest $url -OutFile $out -UseBasicParsing -UserAgent $UA -TimeoutSec 300
    $h = (Get-FileHash $out -Algorithm SHA256).Hash
    Say "  downloaded $name ($([math]::Round((Get-Item $out).Length / 1KB)) KB) from $url"
    Say "    sha256 $h"
    $out
}
function Get-Release([string]$repo, [string]$tag) {
    $api = if ($tag) { "https://api.github.com/repos/$repo/releases/tags/$tag" } else { "https://api.github.com/repos/$repo/releases/latest" }
    Invoke-RestMethod $api -UserAgent $UA -TimeoutSec 60
}
function Expand-To([string]$zip) {
    $dir = Join-Path $env:TEMP ('occ-mod-' + [IO.Path]::GetFileNameWithoutExtension($zip))
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    Expand-Archive -LiteralPath $zip -DestinationPath $dir -Force
    $dir
}
# copy a folder tree over a game folder: back up what gets overwritten, record what gets added
function Install-Tree([string]$game, [string]$src, [string]$dest) {
    $gameBk = Join-Path $Bk ($game -replace '[^A-Za-z0-9]', '')
    foreach ($f in Get-ChildItem -LiteralPath $src -Recurse -File) {
        $rel = $f.FullName.Substring($src.TrimEnd('\').Length + 1)
        $target = Join-Path $dest $rel
        $entry = [ordered]@{ game = $game; path = $target; backup = $null }
        if (Test-Path -LiteralPath $target) {
            $b = Join-Path $gameBk $rel
            New-Item -ItemType Directory -Force (Split-Path $b) | Out-Null
            if (-not (Test-Path -LiteralPath $b)) { Copy-Item -LiteralPath $target -Destination $b -Force }   # keep the very first original
            $entry.backup = $b
        }
        New-Item -ItemType Directory -Force (Split-Path $target) | Out-Null
        Copy-Item -LiteralPath $f.FullName -Destination $target -Force
        if (-not ($manifest | Where-Object { $_.path -eq $target })) { $script:manifest += [pscustomobject]$entry }
        Say "    $(if ($entry.backup) { 'replaced' } else { 'added   ' }) $rel"
    }
    Save-Manifest
}
function Find-Gog([string]$name) {
    foreach ($k in Get-ChildItem 'HKLM:\SOFTWARE\WOW6432Node\GOG.com\Games' -ErrorAction SilentlyContinue) {
        $p = Get-ItemProperty $k.PSPath
        if ($p.gameName -eq $name -and $p.path -and (Test-Path $p.path)) { return $p.path }
    }
    $null
}
$tests = @()

Say "== Install $((Get-Date).ToString('yyyy-MM-dd HH:mm'))"

# ---- 1. Mafia: ThirteenAG widescreen fix -------------------------------------------------------------------
if ($Only -in '', 'Mafia') { try {
    Say 'Mafia - Widescreen Fix'
    $dir = Find-Gog 'Mafia'; if (-not $dir) { throw 'Mafia folder not found' }
    $rel = Get-Release 'ThirteenAG/WidescreenFixesPack' 'mafia'
    $asset = @($rel.assets | Where-Object { $_.name -like '*.zip' })[0]
    if (-not $asset) { throw 'no .zip in the release' }
    Say "  release published $($rel.published_at)"
    $zip = Get-File $asset.browser_download_url $asset.name
    $src = Expand-To $zip
    Install-Tree 'Mafia' $src $dir
    $exe = Join-Path $dir 'Game.exe'
    if (Test-Path $exe) {
        # GOG runs Game.exe with these Windows compatibility settings; without them it can quit at start. Same as the
        # Compatibility tab in the file's Properties, for this user only. -Restore removes it.
        $layers = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers'
        if (-not (Test-Path $layers)) { New-Item $layers -Force | Out-Null }
        if (-not (Get-ItemProperty $layers -Name $exe -ErrorAction SilentlyContinue)) {
            New-ItemProperty $layers -Name $exe -Value '~ WINXPSP3 HIGHDPIAWARE' -PropertyType String -Force | Out-Null
            $script:manifest += [pscustomobject]@{ game = 'Mafia'; path = "reg:$exe"; backup = $null }; Save-Manifest
            Say '    set compatibility: Windows XP SP3 + high-DPI aware (as GOG uses)'
        }
        $tests += @{ game = 'Mafia'; exe = $exe; args = ''; cwd = $dir }
    }
    Say '  ok'
} catch { Say "  NOT INSTALLED: $($_.Exception.Message)" } }

# ---- 2. SimCity 3000 Unlimited: widescreen ----------------------------------------------------------------
# GOG publishes a patched SC3U.exe on its support site; if that can't be fetched, apply the well-known community patch:
# two resolution-check routines are made to return at once (bytes "C2 08 00 90" = ret 8; nop), which unlocks every resolution.
# Each pattern must occur exactly once, or nothing is changed.
function Find-Bytes([byte[]]$hay, [byte[]]$needle) {                # all offsets of $needle in $hay (fast: string search on hex)
    $h = [BitConverter]::ToString($hay); $n = [BitConverter]::ToString($needle)
    $hits = @(); $i = $h.IndexOf($n, [StringComparison]::Ordinal)
    while ($i -ge 0) { if ($i % 3 -eq 0) { $hits += $i / 3 }; $i = $h.IndexOf($n, $i + 1, [StringComparison]::Ordinal) }
    , $hits
}
if ($Only -in '', 'SimCity') { try {
    Say 'SimCity 3000 Unlimited - widescreen'
    $dir = Find-Gog 'SimCity 3000 Unlimited'; if (-not $dir) { throw 'SimCity 3000 Unlimited folder not found' }
    $apps = Join-Path $dir 'Apps'; $exePath = Join-Path $apps 'SC3U.exe'
    if (-not (Test-Path $exePath)) { throw "$exePath not found" }
    $stage = Join-Path $env:TEMP 'occ-mod-sc3u-apps'; if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
    New-Item -ItemType Directory -Force $stage | Out-Null
    $got = $false
    try {
        $att = Invoke-RestMethod 'https://support.gog.com/api/v2/help_center/articles/360018687573/attachments.json' -UserAgent $UA -TimeoutSec 60
        $a = @($att.article_attachments | Where-Object { $_.file_name -match '\.(zip|exe)$' })[0]
        if ($a) {
            $file = Get-File $a.content_url $a.file_name
            if ($file -like '*.zip') { $new = Get-ChildItem (Expand-To $file) -Recurse -Filter 'SC3U.exe' | Select-Object -First 1; if ($new) { Copy-Item $new.FullName (Join-Path $stage 'SC3U.exe'); $got = $true } }
            else { Copy-Item $file (Join-Path $stage 'SC3U.exe'); $got = $true }
            if ($got) { Say '  using GOG''s widescreen SC3U.exe' }
        }
    } catch { }
    if (-not $got) {
        Say '  GOG''s file is not downloadable; applying the community widescreen patch instead'
        $bkExe = Join-Path $Bk 'SimCity3000Unlimited\SC3U.exe'
        $orig = if (Test-Path $bkExe) { $bkExe } else { $exePath }       # always patch the original, never a patched copy
        $bytes = [IO.File]::ReadAllBytes($orig)
        $patch = [byte[]](0xC2, 0x08, 0x00, 0x90)
        foreach ($pat in @([byte[]](0x8B, 0x4C, 0x24, 0x04, 0x8B, 0x44, 0x24, 0x08, 0x53), [byte[]](0x8B, 0x4C, 0x24, 0x04, 0x8B, 0x54, 0x24, 0x08, 0x81, 0xF9))) {
            $hits = Find-Bytes $bytes $pat
            if ($hits.Count -ne 1) { throw "patch pattern found $($hits.Count) times (expected 1): this SC3U.exe is a different build, left unchanged" }
            [Array]::Copy($patch, 0, $bytes, $hits[0], 4)
            Say ('    patched at offset 0x{0:X}' -f $hits[0])
        }
        [IO.File]::WriteAllBytes((Join-Path $stage 'SC3U.exe'), $bytes)
    }
    Install-Tree 'SimCity 3000 Unlimited' $stage $apps
    Add-Type -AssemblyName System.Windows.Forms
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'SimCity 3000 Unlimited (widescreen).lnk'
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
    $s.TargetPath = $exePath; $s.Arguments = "-intro:off -r$($b.Width)x$($b.Height)x32"; $s.WorkingDirectory = $apps; $s.Save()
    if (-not ($manifest | Where-Object { $_.path -eq $lnk })) { $script:manifest += [pscustomobject]@{ game = 'SimCity 3000 Unlimited'; path = $lnk; backup = $null } }
    Save-Manifest
    Say "  desktop shortcut: $lnk  (runs at $($b.Width)x$($b.Height))"
    $tests += @{ game = 'SimCity 3000 Unlimited'; exe = $exePath; args = "-intro:off -r$($b.Width)x$($b.Height)x32"; cwd = $apps }
    Say '  ok'
} catch { Say "  NOT INSTALLED: $($_.Exception.Message)" } }

# ---- 3. The Ultimate DOOM: UZDoom ----------------------------------------------------------------------
if ($Only -in '', 'Doom') { try {
    Say 'The Ultimate DOOM - UZDoom'
    $doom = Find-Gog 'The Ultimate DOOM'; if (-not $doom) { throw 'Ultimate DOOM folder not found' }
    $wad = Get-ChildItem $doom -Recurse -Filter 'DOOM.WAD' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $wad) { throw "DOOM.WAD not found under $doom" }
    $rel = Get-Release 'UZDoom/UZDoom' $null
    $asset = @($rel.assets | Where-Object { $_.name -like '*.zip' -and $_.name -match 'win|windows' -and $_.name -notmatch 'arm|pdb|debug|symbols' })[0]
    if (-not $asset) { throw "no Windows .zip in UZDoom $($rel.tag_name)" }
    Say "  UZDoom $($rel.tag_name), published $($rel.published_at)"
    $zip = Get-File $asset.browser_download_url $asset.name
    $src = Expand-To $zip
    $exe = Get-ChildItem $src -Recurse -Filter 'uzdoom.exe' | Select-Object -First 1
    if (-not $exe) { throw 'no uzdoom.exe in the download' }
    $dest = Join-Path $env:USERPROFILE 'Games\UZDoom'
    Install-Tree 'UZDoom' $exe.DirectoryName $dest
    $lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'The Ultimate DOOM (UZDoom).lnk'
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
    $s.TargetPath = Join-Path $dest 'uzdoom.exe'; $s.Arguments = "-iwad `"$($wad.FullName)`""; $s.WorkingDirectory = $dest; $s.Save()
    if (-not ($manifest | Where-Object { $_.path -eq $lnk })) { $script:manifest += [pscustomobject]@{ game = 'UZDoom'; path = $lnk; backup = $null } }
    if (-not ($manifest | Where-Object { $_.path -eq $dest })) { $script:manifest += [pscustomobject]@{ game = 'UZDoom'; path = $dest; backup = $null } }
    Save-Manifest
    Say "  desktop shortcut: $lnk  (plays $($wad.FullName))"
    $tests += @{ game = 'The Ultimate DOOM (UZDoom)'; exe = (Join-Path $dest 'uzdoom.exe'); args = "-iwad `"$($wad.FullName)`""; cwd = $dest }
    Say '  ok'
} catch { Say "  NOT INSTALLED: $($_.Exception.Message)" } }

# ---- launch test: start each, see that it is still running after 12 s, close it ------------------------------------
if (-not $NoTest) {
    Say 'Launch test (each game opens for about 12 seconds, then closes)'
    foreach ($t in $tests) {
        try {
            $since = Get-Date
            $p = if ($t.args) { Start-Process -FilePath $t.exe -ArgumentList $t.args -WorkingDirectory $t.cwd -PassThru } else { Start-Process -FilePath $t.exe -WorkingDirectory $t.cwd -PassThru }
            Start-Sleep -Seconds 12
            $p.Refresh()
            $state = if (-not $p.HasExited) { 'RUNNING' } else { "EXITED (code $($p.ExitCode))" }
            if (-not $p.HasExited) { $p.CloseMainWindow() | Out-Null; Start-Sleep 2; if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force } }
            # Smart App Control / code integrity blocks, if this account may read that log
            $blocked = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-CodeIntegrity/Operational'; StartTime = $since; Id = 3033, 3077, 3089 } -ErrorAction SilentlyContinue |
                         ForEach-Object { [regex]::Match($_.Message, '[A-Za-z]:\\[^\s]+?\.(dll|asi|exe)').Value } | Where-Object { $_ } | Select-Object -Unique)
            Say "  $($t.game): $state$(if ($blocked) { " - Windows blocked: $($blocked -join ', ')" })"
        } catch { Say "  $($t.game): could not start - $($_.Exception.Message)" }
        Start-Sleep -Seconds 2
    }
}
Say "Backups and undo list: $Bk   (run game-mods.bat restore to undo everything)"
