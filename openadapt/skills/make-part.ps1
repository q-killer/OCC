<#
  make-part.ps1 - describe a part, get a printable STL and a STEP file for CAD.
  The local model writes CadQuery (Python) with every key size as a named variable; the kit runs it in a separate,
  locked-down process and checks the result in code: does it run, is it one valid solid sitting flat on the bed,
  do the sizes you asked for appear, and does the overall size match. Problems go back to the model (2 retries).
  Model: settings.json "cad_model" if set, else gemma4:12b (18/18 in tools\cad\cad-bench.ps1), else the
  CadQuery-tuned Qwen, else the kit's coding model. Optional: slice it with PrusaSlicer/OrcaSlicer (skills\printer.json).
  Printing is a separate task (print-part.ps1) that needs YES.

    .\make-part.ps1 -Description 'wall bracket for a 22mm pipe, 3mm wall, two M4 screw holes'
    .\make-part.ps1 -Description 'box 80 x 50 x 30 mm, 2mm walls, open top' -Slice yes
#>
param(
    [Parameter(Mandatory)][string]$Description,
    [ValidateSet('yes', 'no', '')][string]$Slice = 'no',
    [string]$OutDir = (Join-Path $PSScriptRoot '..\logs\parts'),
    [int]$Retries = 2
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\llm.ps1')
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$Kit = Split-Path $Root -Parent
$cfgFile = Join-Path $PSScriptRoot 'printer.json'
$cfg = if (Test-Path $cfgFile) { Get-Content $cfgFile -Raw | ConvertFrom-Json } else { [pscustomobject]@{} }
$doSlice = $Slice -eq 'yes' -or [bool]$cfg.auto_slice
$runner = Join-Path $Kit 'tools/cad/cad_run.py'

# ---- CadQuery and a model ------------------------------------------------------------------------------
$py = Get-KitPython
if (-not $py) { throw 'No kit Python. Run openadapt\setup-openadapt.ps1 (Windows) or setup-platform.ps1 -OpenAdapt first.' }
& { $ErrorActionPreference = 'Continue'; & $py -c "import cadquery" 2>$null }
if ($LASTEXITCODE -ne 0) { throw 'Part design needs CadQuery: on the page open Setup > Add-ons > Part design (or run tools\cad\setup-cad.ps1).' }
$url = if ($env:FK_OLLAMA) { $env:FK_OLLAMA } elseif ($env:OLLAMA_HOST -match '^https?://') { $env:OLLAMA_HOST } else { 'http://127.0.0.1:11434' }
$have = @(try { (Invoke-RestMethod "$url/api/tags" -TimeoutSec 10).models.name } catch { })
$settings = try { Get-Content (Join-Path $Root 'settings.json') -Raw | ConvertFrom-Json } catch { $null }
$model = @($settings.cad_model, 'gemma4:12b', 'hf.co/yuvit-batra/qwen2.5-coder-7b-cadquery-gguf:Q4_K_M') |
         Where-Object { $m = $_; $m -and ($have | Where-Object { $_ -eq $m -or $_ -eq "${m}:latest" }) } | Select-Object -First 1
if (-not $model) { $model = Select-Model -Role coder -Url $url }
if (-not $model) { throw 'No model is available: start the model engine (Setup > This computer).' }

New-Item -ItemType Directory -Force $OutDir | Out-Null
$OutDir = (Resolve-Path $OutDir).Path
$slug = (($Description.ToLower() -replace '[^a-z0-9]+', '-').Trim('-'))
if ($slug.Length -gt 40) { $slug = $slug.Substring(0, 40).Trim('-') }
$base = Join-Path $OutDir ("{0}-{1}" -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $slug)

# Sizes the user stated: "22mm", "3 mm", "M4", "80 x 50 x 30 mm", "1/4 in".
$mmVals = [Collections.Generic.List[double]]::new()
foreach ($m in [regex]::Matches($Description, '(\d+(?:\.\d+)?)\s*(mm|millimet\w*|cm|in\b|inch\w*|")', 'IgnoreCase')) {
    $v = [double]$m.Groups[1].Value
    switch -regex ($m.Groups[2].Value.ToLower()) { '^cm' { $v *= 10 } '^(in|")' { $v *= 25.4 } }
    $mmVals.Add([math]::Round($v, 2))
}
foreach ($m in [regex]::Matches($Description, '\bM(\d(?:\.\d)?)\b')) { $mmVals.Add([double]$m.Groups[1].Value) }   # M4 = 4mm screw
$box = $null
if ($Description -match '(\d+(?:\.\d+)?)\s*[x×]\s*(\d+(?:\.\d+)?)\s*[x×]\s*(\d+(?:\.\d+)?)\s*(mm|cm|in)?') {
    $k = switch ($Matches[4]) { 'cm' { 10 } 'in' { 25.4 } default { 1 } }
    $box = @(([double]$Matches[1] * $k), ([double]$Matches[2] * $k), ([double]$Matches[3] * $k)) | Sort-Object   # () needed: ',' binds before '*'
    foreach ($b in $box) { $mmVals.Add([math]::Round($b, 2)) }
}

$system = @"
You write CadQuery (Python) code for 3D-printable functional parts.
Rules: start with 'import cadquery as cq'. Put the finished part, one solid, in a variable named result.
Units are millimetres. Put EVERY size the user gave, and every other key size, in a named variable at the top with a short
comment, e.g.  pipe_d = 22  # pipe diameter (user)
The part rests on the bed: its lowest point at Z = 0 (e.g. box(..., centered=(True, True, False))), Z up.
Screw clearance holes: M3 3.4, M4 4.5, M5 5.5 mm unless the user says otherwise. Minimum wall 1.2 mm.
CadQuery details that are easy to get wrong:
- polygon(n, d): d is the diameter across the CORNERS. A hexagon F across the flats needs d = F / cos(30 deg) = F * 1.1547.
- To subtract, build the tool first and pass it: base.cut(tool). Holes straight through a face: .faces('>Z').workplane().hole(d).
- Counts (range, polarArray, rarray) must be whole numbers: wrap them in int().
Reply with only the code, short (under 80 lines): no explanation, no markdown.
"@
$user = "Part: $Description"

function Get-Code([string]$text) {
    $m = [regex]::Match($text, '```(?:python|py)?\s*\r?\n([\s\S]*?)```')
    $c = if ($m.Success) { $m.Groups[1].Value } else { $text }
    if ($c -notmatch 'import cadquery') { $c = "import cadquery as cq`n" + $c }
    $c.Trim()
}
function Invoke-Part([string]$Src) {
    # The model's code runs in its own Python process: cad_run.py refuses file, network and process access, and a
    # part that takes longer than 90 s is stopped.
    $out = "$Src.out"; $err = "$Src.err"
    $job = Start-Process $py -ArgumentList "-I `"$runner`" `"$Src`" `"$base`"" -RedirectStandardOutput $out -RedirectStandardError $err -PassThru -NoNewWindow
    $null = $job.Handle
    if (-not $job.WaitForExit(90000)) { Stop-Process -Id $job.Id -Force; return [pscustomobject]@{ ok = $false; error = 'the code ran longer than 90 s (an endless loop?)' } }
    $j = Get-Content $out -Raw -ErrorAction SilentlyContinue
    Remove-Item $out, $err -ErrorAction SilentlyContinue
    if (-not $j) { return [pscustomobject]@{ ok = $false; error = 'the code crashed Python without a message' } }
    $j | ConvertFrom-Json
}

$feedback = ''; $ok = $false; $code = ''; $r = $null
for ($try = 0; $try -le $Retries -and -not $ok; $try++) {
    $msg = if ($feedback) { "$user`n`nYour previous code:`n$code`n`nProblem to fix:`n$feedback`nReply with the corrected full code only." } else { $user }
    Write-Host "$(if ($try) { "Fixing (try $($try + 1))" } else { 'Designing' }) with $model..." -ForegroundColor DarkGray
    $code = Get-Code ([string](Invoke-LLM -Model $model -System $system -User $msg -MaxTokens 2000 -Ctx 16384 -Temperature 0.1 -TimeoutSec 300 -Url $url).Text)
    [IO.File]::WriteAllText("$base.py", $code, [Text.UTF8Encoding]::new($false))
    $r = Invoke-Part "$base.py"
    if (-not $r.ok) { $feedback = "It doesn't run: $($r.error)"; continue }
    $problems = @()
    if ($r.solids -gt 1) { $problems += "It is $($r.solids) separate pieces; make it one solid (union the parts so they touch or overlap)." }
    if ([math]::Abs([double]$r.zmin) -gt 0.05) { $problems += "The lowest point is at Z = $($r.zmin); it must be 0 so the part sits on the bed." }
    if ($box) {
        $got = @($r.bbox | ForEach-Object { [double]$_ } | Sort-Object)
        $diff = @(0..2 | Where-Object { [math]::Abs($got[$_] - $box[$_]) -gt [math]::Max(0.5, 0.02 * $box[$_]) })
        if ($diff) { $problems += "Overall size is $($r.bbox -join ' x ') mm but the user asked for $($box -join ' x ') mm (any orientation)." }
    }
    if ($problems) { $feedback = $problems -join "`n"; continue }
    $ok = $true
}

# ---- report -------------------------------------------------------------------------------------
if (-not $r -or -not $r.ok) { throw "Couldn't produce a valid part after $($Retries + 1) tries. Last problem: $feedback  (code kept in $base.py)" }
Write-Host "`nPART: $Description" -ForegroundColor Cyan
Write-Host ("  Size:      {0} x {1} x {2} mm  ({3} cm3)" -f $r.bbox[0], $r.bbox[1], $r.bbox[2], [math]::Round([double]$r.volume / 1000, 1))
$missing = @($mmVals | Sort-Object -Unique | Where-Object { $v = $_; -not ($code -match ('(?<![\d.])' + [regex]::Escape(($v -as [string])) + '(?![\d])')) -and
                                                          -not ($box -and ($box | Where-Object { [math]::Abs($_ - $v) -lt 0.01 })) })
if ($mmVals.Count) { Write-Host "  Your sizes: $(($mmVals | Sort-Object -Unique) -join ', ') mm$(if ($missing) { "  - NOT found in the code: $($missing -join ', ') (check these)" } else { ' - all appear in the code' })" -ForegroundColor $(if ($missing) { 'Yellow' } else { 'Green' }) }
if (-not $ok) { Write-Host "  Unresolved: $feedback" -ForegroundColor Yellow }
$vars = @($code -split "`n" | Where-Object { $_ -match '^\s*[a-z_][a-z0-9_]*\s*=\s*[\d.]+\s*(#.*)?$' } | Select-Object -First 15)
if ($vars) { Write-Host '  Sizes (edit the .py and run it again to change any):'; $vars | ForEach-Object { Write-Host "    $($_.Trim())" -ForegroundColor DarkGray } }
if ($r.svg -and (Test-Path $r.svg) -and ((Get-KitPlatform).IsWindows)) { Start-Process $r.svg }      # the preview drawing, in the browser

# ---- optional slicing ---------------------------------------------------------------------------
if ($doSlice) {
    if (-not $cfg.slicer -or -not (Test-Path $cfg.slicer)) { Write-Warning 'Slicing skipped: set "slicer" (and "slicer_profile") in skills\printer.json.' }
    else {
        $tmpl = if ($cfg.slice_args) { @($cfg.slice_args) } else { @('--export-gcode', '--load', '{profile}', '--output', '{gcode}', '{stl}') }   # PrusaSlicer
        $sargs = @($tmpl | ForEach-Object { $_.Replace('{profile}', [string]$cfg.slicer_profile).Replace('{gcode}', "$base.gcode").Replace('{stl}', "$base.stl") })
        Write-Host "Slicing with $(Split-Path $cfg.slicer -Leaf)..." -ForegroundColor DarkGray
        Invoke-Native { & $cfg.slicer @sargs } | Out-Null
        if (Test-Path "$base.gcode") {
            $g = Get-Content "$base.gcode" -Tail 400 | Out-String
            $time = if ($g -match 'estimated printing time[^=]*=\s*(.+)') { $Matches[1].Trim() } else { '?' }
            $gram = if ($g -match 'filament used \[g\]\s*=\s*([\d.]+)') { "$($Matches[1]) g" } else { '?' }
            Write-Host "  Sliced:    $base.gcode  (time $time, filament $gram)" -ForegroundColor Green
            Write-Host "  To print:  ask.bat print the last part   (needs YES)"
        } else { Write-Warning 'The slicer produced no G-code. Check slicer_profile in printer.json.' }
    }
}
Write-Host "  Files:     $base.stl (to print) / .step (for CAD) / .py (the design)$(if ($r.svg) { ' / .svg (drawing)' })"
