<#
  manifest.ps1 - list every file of the kit with its SHA-256 and purpose, and check a copy against that list.
  Read-only (-Make writes MANIFEST.txt only). No admin, no network. Windows PowerShell 5.1 or PowerShell 7.
    powershell -ExecutionPolicy Bypass -File tools\manifest.ps1 -Verify     (or double-click tools\verify-kit.bat)
        recomputes every file's SHA-256 and reports files that were CHANGED, MISSING, or ADDED (scripts that are not
        part of the release, sitting next to ones that are). Exit code 0 = matches the release, 1 = differences.
    pwsh tools/manifest.ps1 -Make -Version 7.3
        writes MANIFEST.txt for a release (run by whoever packages the kit).

  MANIFEST.txt: one line per file: SHA-256 <tab> bytes <tab> path <tab> purpose. The purpose is the first line of
  the file's own header comment, so the list says in plain words what each file is for. MANIFEST.txt does not list
  itself; the release zip's SHA-256 is published next to the zip, and covers MANIFEST.txt.
  Folders the kit creates when installed (Python, Ollama, models, logs, backups, downloads) are not part of the
  release and are not checked.
#>
param([switch]$Make, [switch]$Verify, [string]$Version = '', [string]$Kit = (Split-Path $PSScriptRoot -Parent))
$ErrorActionPreference = 'Stop'
$ManifestPath = Join-Path $Kit 'MANIFEST.txt'
$Shipped = '^(android|assets|openadapt|tools)/|^[^/]+$'                 # top-level files and these folders (.github is GitHub's, not the kit's)
$Runtime = '(^|/)(__pycache__|logs|python|home|browsers|bin|venv|\.venv|site-packages|node_modules|cache|work|openadapt-demo|results|closeouts|_backup|\.gradle)(/|$)|^android/(app/build/|OCC\.apk$|local\.properties$)'
$ScriptExt = '\.(ps1|psm1|bat|cmd|py|sh|command|js|html|vbs)$'
$Editable = @('openadapt/settings.json', 'openadapt/agent/soul.md')     # meant to be changed by the owner: reported, not a failure

function Get-Rel([string]$full) { $full.Substring($Kit.TrimEnd('\', '/').Length + 1) -replace '\\', '/' }
function Get-KitFiles {
    Get-ChildItem -LiteralPath $Kit -Recurse -File -Force | ForEach-Object { $_ | Add-Member -NotePropertyName Rel -NotePropertyValue (Get-Rel $_.FullName) -PassThru } |
        Where-Object { $_.Rel -match $Shipped -and $_.Rel -notmatch $Runtime -and $_.Rel -ne 'MANIFEST.txt' -and $_.Name -notmatch '^(\.DS_Store|Thumbs\.db|desktop\.ini)$' } |
        Sort-Object Rel
}
function Get-Purpose($f) {
    # The first meaningful line of the file's own header comment, without the leading "name.ext - ".
    $lines = @(Get-Content -LiteralPath $f.FullName -TotalCount 40 -ErrorAction SilentlyContinue)
    $ext = $f.Extension.ToLower(); $line = ''
    switch -Regex ($ext) {
        '^\.(ps1|psm1)$' {
            $in = $false
            foreach ($l in $lines) {
                if ($l -match '^\s*<#') { $in = $true; $l = $l -replace '^\s*<#', '' }
                $t = ($l -replace '^\s*#\s?', '').Trim()
                if (($in -or $l -match '^\s*#') -and $t -and $t -notmatch '^(requires|!)') { $line = $t; break }
            }
        }
        '^\.(bat|cmd)$' { $line = ($lines | Where-Object { $_ -match '^\s*(rem|::)\s+\S' } | Select-Object -First 1) -replace '^\s*(rem|::)\s+', '' }
        '^\.py$' {
            $doc = $false
            foreach ($l in $lines) {
                if ($l -match '^#!' -or $l -match 'coding[:=]') { continue }
                if ($doc) { if ($l.Trim()) { $line = $l.Trim(); break } else { continue } }
                if ($l -match '^\s*("""|'''''')\s*$') { $doc = $true; continue }        # docstring starting on the next line
                if ($l -match '^\s*("""|''''''|#)\s*(.*?)\s*("""|'''''')?\s*$' -and $Matches[2]) { $line = $Matches[2]; break }
            }
        }
        '^\.(sh|command)$' { $line = ($lines | Where-Object { $_ -match '^\s*#\s*\S' -and $_ -notmatch '^#!' } | Select-Object -First 1) -replace '^\s*#\s*', '' }
        '^\.html$' {
            $j = ($lines -join ' ')
            $m = [regex]::Match($j, '<!--\s*(.*?)\s*-->'); if ($m.Success) { $line = $m.Groups[1].Value }
            if (-not $line) { $line = [regex]::Match($j, '<title>(.*?)</title>').Groups[1].Value }
        }
        '^\.md$' { $line = ($lines | Where-Object { $_ -match '^\s*#+\s+\S' } | Select-Object -First 1) -replace '^\s*#+\s+', '' }
        '^\.txt$' { $line = ($lines | Where-Object { $_.Trim() } | Select-Object -First 1) -replace '^\s*#\s*', '' }
        '^\.json$' {
            try {
                $o = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json
                foreach ($k in 'note', 'description', 'title', '_comment', 'name') { if ($o.PSObject.Properties[$k] -and "$($o.$k)") { $line = "$($o.$k)"; break } }
                if ($f.Name -eq 'journey.json' -and $o.title) { $line = "ready-made task: $($o.title) (risk: $($o.risk))" }
            } catch { }
        }
    }
    $known = @{
        'openadapt/settings.json' = 'the kit''s settings (models, how careful the agent is); edited by the Setup page'
        'openadapt/policy.example.json' = 'example IT policy: copy to policy.json to limit what the kit may do (see IT-ADMIN.txt)'
        'openadapt/watch.example.json' = 'example settings for the message watcher (which mailboxes, which rules)'
        'openadapt/skills/gpu-vram.json' = 'graphics cards and their memory, used to pick models that fit the PC'
        'openadapt/skills/printer.example.json' = 'example 3D printer connection for print-part.ps1'
        'openadapt/skills/deal-sources.json' = 'deal sites and their RSS feeds, for deal-watch.ps1'
        'tools/sign-kit.example.json' = 'example code-signing settings for sign-kit.ps1 (Microsoft Artifact Signing)'
        'openadapt/journeys/03-practice-run/macro.json' = 'the recorded steps of the practice task (filling in the sample form)'
        'tools/ms365/read-only-tools.txt' = 'the Microsoft 365 tools away mode may use when it may only read (one pattern per line)'
    }
    if ($known.ContainsKey($f.Rel)) { $line = $known[$f.Rel] }
    if (-not $line -and $ext -notmatch '^\.(png|ico|jpg|svg)$') { $line = [string]($lines | Where-Object { $_ -match '^\s*#\s*\S' } | Select-Object -First 1) -replace '^\s*#\s*', '' }   # other "# comment" files
    $line = ([string]$line -replace '^\S+\.(ps1|psm1|bat|cmd|py|sh|command|html|txt|md|json)\s+-+\s*', '' -replace '\s+', ' ').Trim()
    if (-not $line) {
        $line = switch -Regex ($ext) { '^\.(png|ico|jpg|svg)$' { 'image' } '^\.json$' { 'settings / data (JSON)' } default { '' } }
    }
    if ($line.Length -gt 150) { $line = $line.Substring(0, 147) + '...' }
    $line
}

if ($Make) {
    $files = @(Get-KitFiles)
    $out = New-Object System.Collections.Generic.List[string]
    $out.Add("OPEN CRUISE CONTROL$(if ($Version) { " v$Version" }) - every file in this release, with its SHA-256 and what it is for.")
    $out.Add('Check a copy: double-click tools\verify-kit.bat (or tools\manifest.ps1 -Verify). This file does not list itself;')
    $out.Add('the release zip''s SHA-256, published with the zip, covers it. Columns are separated by tabs.')
    $out.Add("Files: $($files.Count). Generated $((Get-Date).ToString('yyyy-MM-dd')).")
    $out.Add('')
    foreach ($f in $files) {
        $h = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash.ToLower()
        $out.Add("$h`t$($f.Length)`t$($f.Rel)`t$(Get-Purpose $f)")
    }
    [IO.File]::WriteAllLines($ManifestPath, $out, (New-Object Text.UTF8Encoding($false)))
    $blank = @($out | Where-Object { $_ -match "`t$" }).Count
    Write-Host "Wrote $ManifestPath : $($files.Count) files$(if ($blank) { ", $blank without a description" })."
    return
}

# ---- verify (default) -----------------------------------------------------------------------------------
if (-not (Test-Path $ManifestPath)) { throw "No MANIFEST.txt in $Kit." }
$want = @{}
foreach ($l in Get-Content $ManifestPath) {
    $p = $l -split "`t"
    if ($p.Count -ge 3 -and $p[0] -match '^[0-9a-f]{64}$') { $want[$p[2]] = @{ hash = $p[0]; bytes = [long]$p[1] } }
}
Write-Host "Checking $($want.Count) files against MANIFEST.txt ..."
$changed = @(); $missing = @(); $edited = @(); $ok = 0
foreach ($rel in ($want.Keys | Sort-Object)) {
    $full = Join-Path $Kit $rel
    if (-not (Test-Path -LiteralPath $full)) { $missing += $rel; continue }
    $h = (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash.ToLower()
    if ($h -eq $want[$rel].hash) { $ok++ } elseif ($Editable -contains $rel) { $edited += $rel } else { $changed += $rel }
}
# scripts sitting in the kit's own folders that the release does not have
$dirs = @($want.Keys | ForEach-Object { if ($_ -match '/') { $_ -replace '/[^/]+$', '' } else { '.' } } | Sort-Object -Unique)
$added = @()
foreach ($d in $dirs) {
    $full = if ($d -eq '.') { $Kit } else { Join-Path $Kit $d }
    foreach ($f in Get-ChildItem -LiteralPath $full -File -Force -ErrorAction SilentlyContinue) {
        $rel = Get-Rel $f.FullName
        if ($f.Name -match $ScriptExt -and -not $want.ContainsKey($rel) -and $rel -notmatch $Runtime) { $added += $rel }
    }
}
Write-Host "  $ok match"
foreach ($r in $edited) { Write-Host "  edited   $r  (yours to change; fine)" }
foreach ($r in $changed) { Write-Host "  CHANGED  $r" -ForegroundColor Yellow }
foreach ($r in $missing) { Write-Host "  MISSING  $r" -ForegroundColor Yellow }
foreach ($r in $added) { Write-Host "  ADDED    $r  (not part of this release)" -ForegroundColor Yellow }
if ($changed -or $missing -or $added) {
    Write-Host "Differences: $($changed.Count) changed, $($missing.Count) missing, $($added.Count) added. Changes you made yourself (settings, your own tasks) show up here too." -ForegroundColor Yellow
    exit 1
}
Write-Host $(if ($edited) { 'Every file matches the release, apart from your own settings.' } else { 'Every file matches the release.' }) -ForegroundColor Green
exit 0
