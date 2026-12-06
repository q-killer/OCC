<#
  ask.ps1 - Open Cruise Control from the command line: one request in, one approved plan, then it runs.
  Type a request in plain English. A local model (Ollama) picks a journey from journeys\
  and fills in its values; you see the plan and approve it; then it runs (a skill, a program, or a recorded task).
  If Ollama isn't running, falls back to keyword matching (you still approve).

    ask.bat                                   (then type the request - safest, nothing gets mangled)
    ask.bat check slickdeals for a bird feeder with a camera
    .\ask.bat 'anything with a $ sign goes in single quotes in PowerShell'
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    # Every word not attached to a -Name switch becomes part of the request, quoted or not.
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)][string[]]$Prompt,
    [string]$Model,                                    # blank = best installed model for this PC (llm.ps1 Select-Model)
    [string]$OllamaUrl = 'http://127.0.0.1:11434',
    [ValidateSet('ollama', 'openai')][string]$Backend = 'ollama',   # openai = any OpenAI-compatible server (llama-server, LM Studio)
    [ValidateSet('', 'auto', 'none', 'ask')][string]$Approve = '',   # overrides settings.json for this run
    [double]$MinConfidence = 0.6,
    # Fixed task, no planner (scheduled runs): -Journey <id> -Values '{"name":"Acme"}' or a .json file. -Scheduled = nobody is
    # watching: only tasks the trust ladder rates 'auto' are run (trust.ps1); anything else is logged and skipped.
    [string]$Journey,
    [string]$Values,
    [switch]$Scheduled,
    [switch]$RemoteApproved                            # away mode: the owner picked this on their phone. Counts as their OK; runs unattended.
)
$ErrorActionPreference = 'Stop'
$joined = (@($Prompt) -join ' ').Trim()
if (-not $joined -and $Journey) { $joined = "scheduled: $Journey" }
Remove-Variable Prompt; $Prompt = $joined          # plain string from here on (the parameter was typed string[])
if ($Backend -eq 'openai' -and $OllamaUrl -eq 'http://127.0.0.1:11434') { $OllamaUrl = 'http://127.0.0.1:8081' }
. (Join-Path $PSScriptRoot 'planner.ps1')
if (-not $Model) { $Model = Select-Model -Role planner -Url $OllamaUrl -Backend $Backend }
$env:FK_MODEL = $Model; $env:FK_OLLAMA = $OllamaUrl; $env:FK_BACKEND = $Backend
if ($RemoteApproved) { $Scheduled = [switch]$true }
$env:FK_SCHEDULED = $(if ($Scheduled) { '1' } else { '' })                         # skills: nobody is watching, don't open windows   # skills that need the model read these
$Root   = $PSScriptRoot
$JRoot  = Join-Path $Root 'journeys'
$Py     = Get-KitPython                                    # platform.ps1 (via planner -> llm.ps1)
$LogDir = Join-Path $Root 'logs'
New-Item -ItemType Directory -Force $LogDir, (Join-Path $LogDir 'runs') | Out-Null

function Write-Log([hashtable]$entry) {
    $entry.time = (Get-Date).ToString('o')
    $entry.computer = [Environment]::MachineName; $entry.user = [Environment]::UserName      # who and where, for activity reports
    ($entry | ConvertTo-Json -Compress -Depth 6) | Add-Content -Encoding UTF8 (Join-Path $LogDir 'journeys.jsonl')
}

# ---- load journeys ----------------------------------------------------------------
$journeys = @(Get-ChildItem $JRoot -Directory | Sort-Object Name | ForEach-Object {
    $f = Join-Path $_.FullName 'journey.json'
    if (Test-Path $f) {
        $j = Get-Content $f -Raw | ConvertFrom-Json
        $j | Add-Member -NotePropertyName dir -NotePropertyValue $_.FullName
        if ((-not $j.platforms -or @($j.platforms) -contains (Get-KitPlatform).OS) -and (Test-PolicyTask $j.id)) { $j }   # "platforms": ["windows"]; policy.json
    }
})
if ($journeys.Count -eq 0) { throw "No journeys found in $JRoot" }
function Assert-Engine { if (-not $Py) { throw "The kit's Python isn't installed for $((Get-KitPlatform).Key). Run the installer again (or setup-openadapt.ps1 on Windows, setup-platform.ps1 -OpenAdapt elsewhere)." } }
if (-not $Prompt) {
    $Prompt = Read-Host 'What would you like me to do? (Enter = assess this PC)'
    if (-not $Prompt) { $Prompt = 'assess this PC' }
}
if ($Prompt -match '(under|over|below|above|less than|more than|max|budget)\s*([,.]|$)') {
    Write-Host "Note: a price may be missing from your request. In PowerShell, `$50 inside double quotes becomes nothing - use single quotes or type the request at the prompt." -ForegroundColor Yellow
}

# ---- planners -----------------------------------------------------------------------
$script:cascadeTrace = $null
function Invoke-ModelPlanner([string]$text) {
    if ($Model -eq 'cascade') {
        $r = Invoke-Cascade -Text $text -Journeys $journeys -OllamaUrl $OllamaUrl -MinConfidence $MinConfidence
        $script:cascadeTrace = $r.Trace; $script:Model = $r.Model        # e.g. cascade:lfm3:1.7b
        return $r.Plan
    }
    (Invoke-Planner -Text $text -Journeys $journeys -Model $Model -OllamaUrl $OllamaUrl -Backend $Backend).Plan
}

function Invoke-KeywordPlanner([string]$text) {
    $words = @(($text.ToLower() -split '\W+') | Where-Object { $_.Length -gt 2 })
    $best = $journeys | ForEach-Object {
        $hay = ("$($_.title) $($_.description) " + (@($_.keywords) -join ' ')).ToLower()
        [pscustomobject]@{ j = $_; score = @($words | Where-Object { $hay.Contains($_) }).Count }
    } | Sort-Object score -Descending | Select-Object -First 1
    [pscustomobject]@{
        journey_id = $(if ($best.score -gt 0) { $best.j.id } else { 'none' })
        confidence = [math]::Min(0.75, 0.25 * $best.score)        # keyword matches never look certain
        params     = [pscustomobject]@{}
        reason     = "keyword match ($($best.score) words)"
        question   = ''
    }
}

if ($Journey) {
    $fixed = [pscustomobject]@{}
    if ($Values) {
        $raw = if (Test-Path $Values -ErrorAction SilentlyContinue) { Get-Content $Values -Raw } else { $Values }
        $fixed = $raw | ConvertFrom-Json
        # From the kit's page: { prompt, proposed (the model's values), values (what the person approved) }.
        if ($fixed.PSObject.Properties['values'] -and $fixed.PSObject.Properties['proposed']) {
            if ($fixed.prompt) { $Prompt = [string]$fixed.prompt }
            $script:Via = if ($fixed.via) { [string]$fixed.via } else { 'page' }
            $script:FinalValues = $fixed.values
            $fixed = $fixed.proposed
        }
    }
    $plan = [pscustomobject]@{ journey_id = $Journey; confidence = 1.0; params = $fixed; reason = 'fixed task (no planner)'; question = '' }
    $how = if ($script:FinalValues) { "local model ($Model, via $($script:Via))" } else { 'fixed' }
}
else { try   { $plan = Invoke-ModelPlanner $Prompt; $how = "local model ($Model)" }
catch { Write-Warning "Local model unavailable ($($_.Exception.Message)). Using keyword matching."
        $plan = Invoke-KeywordPlanner $Prompt; $how = 'keyword matching' } }

$j = $journeys | Where-Object { $_.id -eq $plan.journey_id } | Select-Object -First 1
$fio = $journeys | Where-Object { $_.id -eq 'figure-it-out' } | Select-Object -First 1
if ((-not $j -or [double]$plan.confidence -lt $MinConfidence) -and $fio -and -not $Scheduled -and -not $Journey -and -not [Console]::IsInputRedirected) {
    # No task fits: offer to work it out on screen, and (if it works) save it as a new task.
    Write-Host "`nNone of my tasks fits that well (confidence $([math]::Round([double]$plan.confidence,2)))." -ForegroundColor Yellow
    if ((Read-Host 'Shall I try to work it out on screen, step by step? You approve anything that changes things. [y/N]') -match '^(y|yes)$') {
        $plan = [pscustomobject]@{ journey_id = 'figure-it-out'; confidence = 1.0; params = [pscustomobject]@{ task = $Prompt }; reason = 'no task fits: working it out'; question = '' }
        $j = $fio
    }
}
if (-not $j -or [double]$plan.confidence -lt $MinConfidence) {
    Write-Host "`nI'm not confident which task you mean (confidence $([math]::Round([double]$plan.confidence,2)))." -ForegroundColor Yellow
    if ($plan.question) { Write-Host "Question: $($plan.question)" }
    Write-Host 'Tasks I know:'; $journeys | ForEach-Object { Write-Host "  - $($_.title)" }
    Write-Log @{ prompt = $Prompt; planner = $how; model = $Model; confidence = $plan.confidence; outcome = 'unsure'; plan = $plan }
    return
}

# ---- fill + validate values (model values are suggestions; patterns are enforced) ----
# What the model proposed vs what you end up approving is the learning signal: every change you make is logged
# and becomes a test case (compare-models.ps1 -Suite real) and part of the task's track record.
$proposed = @{}; $edits = [ordered]@{}
foreach ($p in @($j.params) | Where-Object { $_ }) {
    if ($plan.params -and $plan.params.PSObject.Properties[$p.name]) { $proposed[$p.name] = [string]$plan.params.($p.name) }
}
function Read-Value($p, [string]$current) {
    # Ask for one value until it matches the param's pattern (3 tries). Returns $null if given up.
    # Run by the agent or a script (-NonInteractive) there is nobody to ask: say what a valid value looks like and stop.
    if (-not [Environment]::UserInteractive -or ([Environment]::GetCommandLineArgs() -match '^-NonI').Count) {
        Write-Host "  $($p.name) must be: $($p.description)$(if ($p.pattern) { " (pattern $($p.pattern))" })" -ForegroundColor Yellow
        return $null
    }
    for ($t = 1; $t -le 3; $t++) {
        $v = Read-Host "  $($p.description)$(if ($current) { " [$current]" })"
        if (-not $v -and $current) { return $current }
        if (-not $v -and -not $p.required) { return '' }
        if ($v -and (-not $p.pattern -or $v -match $p.pattern)) { return $v }
        Write-Host "  '$v' doesn't look valid for $($p.name)." -ForegroundColor Yellow
    }
    $null
}
function Set-Edit([string]$name, [string]$to) {
    $from = [string]$proposed[$name]
    if ($from -ne $to) { $edits[$name] = [ordered]@{ from = $from; to = $to } } elseif ($edits.Contains($name)) { $edits.Remove($name) }
}
$vals = [ordered]@{}
foreach ($p in @($j.params) | Where-Object { $_ }) {
    $v = [string]$proposed[$p.name]
    if ($script:FinalValues -and $script:FinalValues.PSObject.Properties[$p.name]) { $v = [string]$script:FinalValues.($p.name); Set-Edit $p.name $v }
    if (-not $v -and $p.default) { $v = [string]$p.default }
    if ((-not $v -and $p.required) -or ($v -and $p.pattern -and $v -notmatch $p.pattern)) {
        if ($v) { Write-Host "  '$v' doesn't look valid for $($p.name)." -ForegroundColor Yellow }
        if ($Scheduled) {
            Write-Log @{ prompt = $Prompt; planner = $how; model = $Model; journey = $j.id; proposed = $proposed; outcome = "cancelled: scheduled run is missing a valid $($p.name)" }
            Write-Host "Scheduled run skipped: no valid $($p.name)."; return
        }
        $v = Read-Value $p ''
        if ($null -eq $v) {
            Write-Host "No valid $($p.name) after 3 tries. Cancelled; nothing was run." -ForegroundColor Yellow
            Write-Log @{ prompt = $Prompt; planner = $how; model = $Model; journey = $j.id; proposed = $proposed; outcome = "cancelled: no valid $($p.name)" }
            return
        }
        if (-not $p.default -or $v -ne [string]$p.default) { Set-Edit $p.name $v }
    }
    $vals[$p.name] = $v
}

# ---- show the plan, ask ------------------------------------------------------------
. (Join-Path $PSScriptRoot 'stats.ps1')
Write-Host "`nPLAN  ($how, confidence $([math]::Round([double]$plan.confidence,2)))" -ForegroundColor Cyan
Write-Host "  Task:  $($j.title)"
if ($plan.reason) { Write-Host "  Why:   $($plan.reason)" }
if ($script:cascadeTrace) { $script:cascadeTrace | ForEach-Object { Write-Host "  Route: $($_.Step): $($_.Result)" -ForegroundColor DarkGray } }
if ($plan.question) { Write-Host "  Note:  $($plan.question)" -ForegroundColor Yellow }
if ($plan.grounding) { Write-Host "  Check: $($plan.grounding)" -ForegroundColor Yellow }
if ($plan.repaired) { Write-Host "  Fixed: $($plan.repaired)" -ForegroundColor DarkGray }
if ($plan.pasted)  { Write-Host "  Pasted text set aside as data ($(@($plan.pasted).Count) block(s)); the planner didn't read it." -ForegroundColor DarkGray }
$showVals = { $i = 0; foreach ($k in $vals.Keys) { $i++; Write-Host ("  {0}. {1}: {2}{3}" -f $i, $k, $vals[$k], $(if ($edits.Contains($k)) { '   (changed by you)' } else { '' })) } }
& $showVals
Write-Host '  Steps:'; @($j.summary) | ForEach-Object { Write-Host "    - $_" }
Write-Host "  Risk:  $($j.risk)"
$rec = Get-TaskRecord -JourneyId $j.id -LogFile (Join-Path $LogDir 'journeys.jsonl')
if ($rec) { Write-Host "  Track: $($rec.Line)" -ForegroundColor DarkGray }
. (Join-Path $PSScriptRoot 'trust.ps1')
$need = if ($j.risk -eq 'irreversible') { 'YES' } else { 'Y' }
# Approval mode (settings.json next to this file, or -Approve):
#   auto (default) - read and reversible tasks just run after a short pause you can interrupt; irreversible ones ask for YES
#   none           - nothing asks, not even irreversible tasks (printing, flashing, deleting). Your call.
#   ask            - every task asks, as before
$settings = [pscustomobject]@{ approve = 'auto'; countdown = 3 }
$setFile = Join-Path $PSScriptRoot 'settings.json'
if (Test-Path $setFile) { (Get-Content $setFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $settings | Add-Member -NotePropertyName $_.Name -NotePropertyValue $_.Value -Force } }
if ($Approve) { $settings.approve = $Approve }
$env:FK_APPROVE = $settings.approve                 # skills with their own safety prompt (print-part) read this
$mustAsk = $settings.approve -eq 'ask' -or ($settings.approve -eq 'auto' -and $j.risk -eq 'irreversible')
$reason = ''; $ans = ''
$interactive = -not [Console]::IsInputRedirected -and -not $Scheduled

# ---- trust ladder (trust.ps1): watch -> preview -> auto, earned by clean runs, lost on any problem ----
$taught = Test-TaughtReplay $j
$trust = Get-TrustLevel -Journey $j -LogFile (Join-Path $LogDir 'journeys.jsonl') -Settings $settings
Write-Host "  Trust: $($trust.Line)" -ForegroundColor $(switch ($trust.Level) { 'auto' { 'Green' } 'preview' { 'Cyan' } default { 'Yellow' } })
# Built-in skills keep the approval mode above; the ladder governs taught tasks. Unattended: a taught task must be 'auto';
# a built-in skill must be read-only or 'auto'.
if ($Scheduled -and -not (Get-KitPolicy).unattended) {
    Write-Log @{ prompt = $Prompt; planner = $how; model = $Model; journey = $j.id; params = $vals; outcome = 'cancelled: unattended runs are switched off by your organization' }
    Write-Host 'Scheduled run skipped: your organization has switched off unattended runs (policy.json).' -ForegroundColor Yellow
    return
}
# Working something out on screen asks questions and waits for yes/no at the console: never without someone there.
if ($Scheduled -and $j.id -eq 'figure-it-out') {
    Write-Log @{ prompt = $Prompt; planner = $how; model = $Model; journey = $j.id; params = $vals; outcome = 'cancelled: working it out needs someone at the computer' }
    Write-Host "Skipped: working something out on screen needs someone at the computer to answer its questions. Save it as a task first, then it can earn trust to run on its own." -ForegroundColor Yellow
    return
}
# Approved from the phone: built-in skills run; a taught task needs at least 'preview' (a 'watch' task needs someone watching).
$phoneOk = $RemoteApproved -and (-not $taught -or $trust.Level -in 'preview', 'auto')
if ($Scheduled -and $trust.Level -ne 'auto' -and ($taught -or $j.risk -ne 'read') -and -not $phoneOk) {
    Write-Log @{ prompt = $Prompt; planner = $how; model = $Model; journey = $j.id; params = $vals; outcome = "cancelled: not yet trusted to run unattended ($($trust.Level))" }
    Write-Host "Scheduled run skipped: '$($j.title)' is at '$($trust.Level)', and only 'auto' tasks run unattended. $($trust.Next)." -ForegroundColor Yellow
    return
}
if ($taught -and $settings.approve -ne 'none' -and $trust.Level -ne 'auto') { $mustAsk = $true }   # watch and preview always ask once
if ($phoneOk) { $mustAsk = $false; $how = "$how, approved by phone" }                              # the phone answer was the OK

if (-not $mustAsk) {
    $ans = $need
    $wait = [int]$settings.countdown
    if ($wait -gt 0 -and $interactive) {
        Write-Host "Running in ${wait}s - press E to change a value, T if it's the wrong task, any other key to stop." -ForegroundColor DarkGray -NoNewline
        $deadline = (Get-Date).AddSeconds($wait); $key = $null
        while ((Get-Date) -lt $deadline -and -not $key) {
            if ([Console]::KeyAvailable) { $key = [Console]::ReadKey($true) } else { Start-Sleep -Milliseconds 100 }
        }
        Write-Host ''
        if ($key) {
            $c = "$($key.KeyChar)".ToLower()
            if ($c -eq 't') { $ans = ''; $reason = 'wrong task' }
            else { $mustAsk = $true; if ($c -eq 'e') { $ans = 'e' } }    # fall through to the full prompt below
        }
    }
}
while ($mustAsk) {
    if ($ans -ne 'e') { $ans = Read-Host "Go ahead? $need = run$(if ($vals.Count) { ', E = change a value' }), T = wrong task, Enter = cancel" }
    if ($ans -eq $need) { break }
    if ($ans -match '^e$' -and $vals.Count) {
        $names = @($vals.Keys)
        $pick = Read-Host "  Which value? (1-$($names.Count) or name)"
        $name = if ($pick -match '^\d+$' -and [int]$pick -ge 1 -and [int]$pick -le $names.Count) { $names[[int]$pick - 1] } else { $names | Where-Object { $_ -eq $pick } | Select-Object -First 1 }
        if ($name) {
            $p = @($j.params) | Where-Object { $_.name -eq $name } | Select-Object -First 1
            $v = Read-Value $p ([string]$vals[$name])
            if ($null -ne $v) { $vals[$name] = $v; Set-Edit $name $v }
            & $showVals
        } else { Write-Host '  No such value.' }
        $ans = ''
        continue
    }
    $reason = if ($ans -match '^t') { 'wrong task' } else { 'not now' }
    break
}
if ($ans -ne $need) {
    Write-Log @{ prompt = $Prompt; planner = $how; model = $Model; confidence = $plan.confidence; journey = $j.id
                 proposed = $proposed; params = $vals; edits = $edits; outcome = 'declined'; reason = $reason }
    Write-Host 'Cancelled. Nothing was run.'; return
}

# ---- run ----------------------------------------------------------------------------
$stamp  = Get-Date -Format 'yyyyMMdd-HHmmss'
$runDir = Join-Path $LogDir "runs\$($j.id)-$stamp"

function Expand-Arg([string]$s) {
    $s = $s.Replace('{root}', $Root).Replace('{journey}', $j.dir).Replace('{run}', $runDir).Replace('{stamp}', $stamp)
    foreach ($k in $vals.Keys) { $s = $s.Replace("{param:$k}", [string]$vals[$k]) }
    if ($s -match '\{latest:([^}]+)\}') {
        $base = Join-Path $JRoot $Matches[1]
        $latest = Get-ChildItem $base -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
        if (-not $latest) { throw "Nothing taught yet in $base - run the matching 'Teach' journey first." }
        $s = $s.Replace($Matches[0], $latest.FullName)
    }
    $s
}

$env:PYTHONNOUSERSITE = '1'

$server = $null; $status = 'ok'; $code = 0
try {
    if ($j.serve) {
        $dir = Join-Path $Root $j.serve.dir
        Assert-Engine
        $sp = @{ FilePath = $Py; PassThru = $true
                 ArgumentList = "-m http.server $($j.serve.port) --bind 127.0.0.1 --directory `"$dir`"" }
        if ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows) { $sp.WindowStyle = 'Hidden' }
        $server = Start-Process @sp
        $up = $false
        for ($i = 0; $i -lt 20 -and -not $up; $i++) {
            Start-Sleep -Milliseconds 300
            try { Invoke-WebRequest "http://127.0.0.1:$($j.serve.port)/" -UseBasicParsing -TimeoutSec 2 | Out-Null; $up = $true } catch { }
        }
        if (-not $up) { throw "Local page server didn't start on port $($j.serve.port)." }
    }
    foreach ($cmd in @($j.commands)) {
        if ($cmd -is [pscustomobject] -and $cmd.ps) {
            # PowerShell skill: { "ps": "skills\\x.ps1", "args": { "Name": "{param:..}" } }
            $script = Join-Path $Root $cmd.ps
            $named = @{}
            if ($cmd.args) {
                foreach ($prop in $cmd.args.PSObject.Properties) {
                    $val = Expand-Arg ([string]$prop.Value)
                    if ($val -ne '') { $named[$prop.Name] = $val }     # blank optional values are left out
                }
            }
            Write-Host "`n> $($cmd.ps) $(($named.GetEnumerator() | ForEach-Object { "-$($_.Key) '$($_.Value)'" }) -join ' ')" -ForegroundColor DarkGray
            & $script @named
            if (-not $?) { $status = 'failed'; break }
        } elseif ($cmd -is [pscustomobject] -and $cmd.macro) {
            # A recorded task: hands.ps1 replays it exactly. If a step fails and someone is here, the agent finishes it.
            if (-not (Get-KitPlatform).IsWindows) { throw 'Recorded tasks replay on Windows only.' }
            Write-Host "`n> replay $($j.title) ($(@($j.summary).Count) steps)" -ForegroundColor DarkGray
            & (Join-Path $Root 'skills\figure-it-out.ps1') -Macro $j.dir -ParamsJson ($vals | ConvertTo-Json -Compress) -Approved
            $code = $LASTEXITCODE
            if ($code -eq 6) { $status = 'failed (a step needed the agent; the task finished)'; break }
            if ($code -eq 2) { $status = 'cancelled: stopped'; break }
            if ($code -ne 0) { $status = "failed (exit $code)"; break }
        } elseif ($cmd -is [pscustomobject] -and $cmd.exe) {
            # Any program (from learn-tool): { "exe": "rea", "args": ["analyze", "{param:path}", {"flag": "--out", "value": "{param:out}"}] }
            # Arguments go to the program as a list, never through a shell, and a blank optional value drops its flag too.
            $exe = Expand-Arg $cmd.exe
            $xargs = @(foreach ($a in @($cmd.args)) {
                if ($a -is [pscustomobject]) { $val = Expand-Arg ([string]$a.value); if ($val -ne '') { $a.flag; $val } }
                else { $val = Expand-Arg ([string]$a); if ($val -ne '') { $val } }
            })
            Write-Host "`n> $exe $($xargs -join ' ')" -ForegroundColor DarkGray
            $global:LASTEXITCODE = 0          # a program that doesn't set one counts as success
            & $exe @xargs
            $code = $LASTEXITCODE
            if ($code -ne 0) { $status = "failed (exit $code)"; break }
        } else {
            # The browser teaching engine (openadapt-flow) was removed in v7.1: record the task again (Record a task).
            $status = "failed: '$($j.title)' was taught with the old browser engine, which is no longer part of the kit. Record it again."
            Write-Host $status -ForegroundColor Yellow; break
        }
    }
} catch {
    $status = "error: $($_.Exception.Message)"
} finally {
    if ($server -and -not $server.HasExited) { Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue }
}

Write-Host "`nResult: $status"
Write-Log @{ prompt = $Prompt; planner = $how; model = $Model; confidence = $plan.confidence; journey = $j.id
             proposed = $proposed; params = $vals; edits = $edits; outcome = $status; run = $runDir }
