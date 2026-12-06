<#
  cad-bench.ps1 - which model designs parts best? Each model writes CadQuery code for the same 6 parts; code runs it
  and measures the solid it makes (sizes, hollow where asked, rounded where asked). No judging by eye or by a model.
    powershell -ExecutionPolicy Bypass -File tools\cad\cad-bench.ps1                 every candidate that's installed
    powershell -ExecutionPolicy Bypass -File tools\cad\cad-bench.ps1 -Models gemma4:12b
  Candidates (pull the ones you want to try):
    gemma4:12b                                                   the kit's general model (no CAD training)
    hf.co/yuvit-batra/qwen2.5-coder-7b-cadquery-gguf:Q4_K_M      Qwen2.5-Coder 7B fine-tuned for CadQuery (~4.7GB)
  (joshuaokolo/C3Dv0 was tried and dropped: 0/18, its code never ran with current CadQuery. ollama rm joshuaokolo/C3Dv0)
  -Retries 1 (default): a failed part gets one more go with the error, the way make-part works; both scores are shown.
  Needs CadQuery in the kit's Python: tools\cad\setup-cad.ps1. Parts land in openadapt\logs\cad-bench\<time>\ as STL+STEP.
#>
param([string[]]$Models, [int]$TimeoutSec = 90, [int]$Retries = 1)
$ErrorActionPreference = 'Stop'
$Kit = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
. (Join-Path $Kit 'openadapt/llm.ps1')
$py = Get-KitPython
if (-not $py) { throw 'No kit Python. Run openadapt\setup-openadapt.ps1 (Windows) or setup-platform.ps1 -OpenAdapt.' }
& $py -c "import cadquery" 2>$null
if ($LASTEXITCODE -ne 0) { throw 'CadQuery is not installed in the kit Python: run tools\cad\setup-cad.ps1' }
$url = if ($env:OLLAMA_HOST -match '^https?://') { $env:OLLAMA_HOST } else { 'http://127.0.0.1:11434' }
$have = @((Invoke-RestMethod "$url/api/tags" -TimeoutSec 10).models.name)
$cands = 'hf.co/yuvit-batra/qwen2.5-coder-7b-cadquery-gguf:Q4_K_M', 'gemma4:12b'
if (-not $Models) { $Models = @($cands | Where-Object { $m = $_; $have | Where-Object { $_ -eq $m -or $_ -eq "${m}:latest" } }) }
$Models = @($Models | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
if (-not $Models) { throw "None of the candidates are installed. For example: ollama pull hf.co/yuvit-batra/qwen2.5-coder-7b-cadquery-gguf:Q4_K_M" }

# Each part: what to ask, the size it must come out (sorted, so orientation doesn't matter), and an extra check.
$parts = @(
    @{ Id = 'plate'; Ask = 'A rectangular mounting plate 100 x 60 x 5 mm with a 6 mm diameter through-hole in each corner, centred 8 mm from both edges.'
       Size = @(5, 60, 100); Check = { param($r) if ($r.volume -lt 100 * 60 * 5 - 5) { $null } else { 'no holes cut' } } }
    @{ Id = 'spacer'; Ask = 'A round spacer: outer diameter 20 mm, a 8 mm diameter hole through the centre, 15 mm tall.'
       Size = @(15, 20, 20); Check = { param($r) $solid = [math]::PI * 100 * 15; if ($r.volume -lt $solid * 0.9 -and $r.volume -gt $solid * 0.7) { $null } else { "volume $($r.volume) doesn't fit a 20 mm tube with an 8 mm hole" } } }
    @{ Id = 'box'; Ask = 'An open-top box, 80 x 50 x 30 mm outside, with 2 mm thick walls and a 2 mm floor.'
       Size = @(30, 50, 80); Check = { param($r) if ($r.volume -lt 80 * 50 * 30 * 0.35) { $null } else { "not hollow (volume $($r.volume))" } } }
    @{ Id = 'bracket'; Ask = 'An L-shaped bracket: a 50 x 30 x 4 mm base plate and a 50 x 30 x 4 mm upright plate joined at a right angle along one 30 mm edge, so it is 50 mm long, 30 mm wide and 50 mm tall.'
       Size = @(30, 50, 50); Check = { param($r) $v = 2 * 50 * 30 * 4; if ([math]::Abs($r.volume - $v) / $v -lt 0.15) { $null } else { "volume $($r.volume) isn't two 4 mm plates" } } }
    @{ Id = 'nut'; Ask = 'A hexagonal nut blank: 10 mm across the flats, 8 mm thick, with a 5 mm diameter hole through the middle.'
       Size = @(8, 10, 11.547); Check = { param($r) if ($r.volume -lt 0.866 * 100 * 8) { $null } else { 'no hole' } } }
    @{ Id = 'cube'; Ask = 'A 25 mm cube with every edge rounded to a 3 mm radius.'
       Size = @(25, 25, 25); Check = { param($r) if ($r.volume -lt 25 * 25 * 25 - 50) { $null } else { 'edges not rounded' } } }
)
$system = @"
You write CadQuery (Python) code for 3D-printable parts.
Rules: start with 'import cadquery as cq'. Put the finished part, one solid, in a variable named result.
Units are millimetres. The part sits on the XY plane with Z up. Use exactly the sizes given.
CadQuery details that are easy to get wrong:
- polygon(n, d): d is the diameter across the CORNERS. A hexagon F across the flats needs d = F / cos(30 deg) = F * 1.1547.
- To subtract, build the tool first and pass it: base.cut(tool). Holes straight through a face: .faces('>Z').workplane().hole(d).
- Counts (range, polarArray, rarray) must be whole numbers: wrap them in int().
Reply with only the code, short (under 60 lines): no explanation, no comments, no markdown.
"@
$stamp = Get-Date -Format 'yyyyMMdd-HHmm'
$outRoot = Join-Path $Kit "openadapt/logs/cad-bench/$stamp"
$runner = Join-Path $PSScriptRoot 'cad_run.py'
$rows = New-Object System.Collections.Generic.List[object]

function Get-Code([string]$text) {
    $m = [regex]::Match($text, '```(?:python|py)?\s*\r?\n([\s\S]*?)```')
    $c = if ($m.Success) { $m.Groups[1].Value } else { $text }
    if ($c -notmatch 'import cadquery') { $c = "import cadquery as cq`n" + $c }
    $c.Trim()
}
foreach ($m in $Models) {
    Write-Host "`n== $m" -ForegroundColor Cyan
    $dir = Join-Path $outRoot ($m -replace '[^\w.-]', '_'); New-Item -ItemType Directory -Force $dir | Out-Null
    foreach ($p in $parts) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $first = $null; $code = ''; $user = $p.Ask
        for ($try = 0; $try -le $Retries; $try++) {
        $row = [ordered]@{ Model = $m; Part = $p.Id; Runs = $false; Size = $false; Shape = $false; Points = 0; Sec = 0; Note = '' }
        try {
            $ans = Invoke-LLM -System $system -User $user -Model $m -Url $url -MaxTokens 1500 -Ctx 8192 -TimeoutSec 300
            $code = Get-Code ([string]$ans.Text)
            $src = Join-Path $dir "$($p.Id).py"
            [IO.File]::WriteAllText($src, $code, (New-Object Text.UTF8Encoding($false)))
            $job = Start-Process $py -ArgumentList "-I `"$runner`" `"$src`" `"$(Join-Path $dir $p.Id)`"" -RedirectStandardOutput "$src.out" -RedirectStandardError "$src.err" -PassThru -NoNewWindow
            $null = $job.Handle
            if (-not $job.WaitForExit($TimeoutSec * 1000)) { Stop-Process -Id $job.Id -Force; throw "the script ran longer than $TimeoutSec s" }
            $r = (Get-Content "$src.out" -Raw) | ConvertFrom-Json
            if (-not $r.ok) { throw "doesn't run: $($r.error)" }
            $row.Runs = $true
            $got = @($r.bbox | ForEach-Object { [double]$_ } | Sort-Object)
            $want = @($p.Size | Sort-Object)
            $off = @(0..2 | Where-Object { [math]::Abs($got[$_] - $want[$_]) -gt [math]::Max(0.5, $want[$_] * 0.02) })
            $row.Size = -not $off
            if ($off) { $row.Note = "size $($got -join ' x ') (want $($want -join ' x '))" }
            $why = & $p.Check $r
            $row.Shape = -not $why
            if ($why) { $row.Note = (@($row.Note, $why) | Where-Object { $_ }) -join '; ' }
        } catch { $row.Note = $_.Exception.Message -replace '\s+', ' ' }
        $row.Points = [int]$row.Runs + [int]$row.Size + [int]$row.Shape
        if ($null -eq $first) { $first = $row.Points }
        if ($row.Points -eq 3 -or $try -eq $Retries) { break }
        # One more go with the problem, the way make-part works (it just doesn't count toward the first-try score).
        $user = "$($p.Ask)`n`nYour previous code:`n$code`n`nProblem to fix: $($row.Note)`nReply with the corrected full code only."
        }
        $row.FirstTry = $first
        $row.Tries = $try + 1
        $row.Sec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
        $rows.Add([pscustomobject]$row)
        $fx = if ($row.Tries -gt 1) { " (first try $first/3)" } else { '' }
        Write-Host ("  {0,-8} {1}/3{2}  {3,5}s  {4}" -f $p.Id, $row.Points, $fx, $row.Sec, $(if ($row.Points -lt 3) { $row.Note })) -ForegroundColor $(if ($row.Points -eq 3) { 'Green' } elseif ($row.Points) { 'Yellow' } else { 'Red' })
    }
}
Write-Host ''
$rows | Group-Object Model | ForEach-Object {
    $pts = ($_.Group | Measure-Object Points -Sum).Sum
    $ft = ($_.Group | Measure-Object FirstTry -Sum).Sum
    Write-Host ("{0,-58} {1,2}/{2} after fixes ({7} first try)  runs {3}/{4}  right size {5}/{4}  avg {6}s" -f $_.Name, $pts, ($_.Count * 3), @($_.Group | Where-Object Runs).Count, $_.Count,
               @($_.Group | Where-Object Size).Count, [math]::Round(($_.Group | Measure-Object Sec -Average).Average, 1), $ft)
}
$csv = Join-Path $outRoot 'results.csv'; $rows | Export-Csv $csv -NoTypeInformation
Write-Host "`nSaved: $csv   (each part's code, STL and STEP are next to it)"
