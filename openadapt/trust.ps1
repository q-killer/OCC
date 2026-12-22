# trust.ps1 - how much a task is trusted, worked out from its track record each time (nothing extra is stored).
#   watch    new or recently failed: asks first, and you watch it run
#   preview  3+ clean runs in a row: one OK
#   auto     8+ clean runs in a row: runs without asking; the only level allowed to run on a schedule
# A clean run = approved as proposed (no value changed) and finished OK. A failure, a changed value or
# "wrong task" resets the streak, so the task drops back to watch. Irreversible tasks never go past preview.
# Thresholds: settings.json  "trust": { "preview_after": 3, "auto_after": 8 }
if (-not (Get-Command Get-TaskRecord -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'stats.ps1') }

function Get-TrustLevel {
    param([Parameter(Mandatory)]$Journey, [string]$LogFile, $Settings)
    $p = 3; $a = 8
    if ($Settings -and $Settings.trust) {
        if ($Settings.trust.preview_after) { $p = [int]$Settings.trust.preview_after }
        if ($Settings.trust.auto_after) { $a = [int]$Settings.trust.auto_after }
    }
    $rec = Get-TaskRecord -JourneyId $Journey.id -LogFile $LogFile
    $s = if ($rec.CleanStreak) { [int]$rec.CleanStreak } else { 0 }
    $level = if ($s -ge $a) { 'auto' } elseif ($s -ge $p) { 'preview' } else { 'watch' }
    $capped = $Journey.risk -eq 'irreversible' -and $level -eq 'auto'
    if ($capped) { $level = 'preview' }
    $next = switch ($level) {
        'watch'   { "$($p - $s) more clean run(s) to preview" }
        'preview' { if ($Journey.risk -eq 'irreversible') { 'irreversible: always previewed' } else { "$($a - $s) more clean run(s) to automatic" } }
        'auto'    { 'runs on its own; any problem drops it back to watch' }
    }
    [pscustomobject]@{ Level = $level; Streak = $s; Next = $next; Line = "$level ($s clean in a row; $next)" }
}

# Does this journey replay something it was shown: a recorded task (journeys\macro-*, macro.json, replayed by hands.ps1)
# or a task the agent worked out on screen and saved (journeys\learned-*)? Those earn trust run by run.
function Test-TaughtReplay($Journey) {
    [bool]$Journey.learned -or [bool](Get-MacroCommand $Journey)
}
function Get-MacroCommand($Journey) { @($Journey.commands) | Where-Object { $_ -is [pscustomobject] -and $_.macro } | Select-Object -First 1 }

# The tasks this computer can run: journeys\*\journey.json, minus any marked for other systems ("platforms": ["windows"]).
function Get-KitJourneys([string]$Root = $PSScriptRoot) {
    $os = if (Get-Command Get-KitPlatform -ErrorAction SilentlyContinue) { (Get-KitPlatform).OS } else { 'windows' }
    @(Get-ChildItem (Join-Path $Root 'journeys') -Directory | Sort-Object Name | ForEach-Object {
        $f = Join-Path $_.FullName 'journey.json'
        if (Test-Path $f) {
            $j = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json
            $j | Add-Member -NotePropertyName dir -NotePropertyValue $_.FullName -Force
            $okOs = -not $j.platforms -or @($j.platforms) -contains $os
            $okPolicy = -not (Get-Command Test-PolicyTask -ErrorAction SilentlyContinue) -or (Test-PolicyTask $j.id)   # policy.json (platform.ps1)
            if ($okOs -and $okPolicy) { $j }
        }
    })
}

# The ready-made tasks the agent may call (use_task), already filtered for this platform and policy.json. Not the
# agent itself, and not saved learned-* tasks: those run the agent, so
# the agent gets their recipes in its prompt instead.
function Export-AgentTasks([string]$Root, [string]$Path) {
    $rows = @(Get-KitJourneys $Root | Where-Object { $_.id -notin 'figure-it-out', 'teach-new' -and $_.id -notlike 'learned-*' } | ForEach-Object {
        $first = ([string]$_.description -split '(?<=\.)\s')[0]
        [ordered]@{ id = $_.id; title = $_.title; risk = [string]$_.risk; macro = $(if (Get-MacroCommand $_) { $_.dir } else { '' })
                    keywords = @(@($_.keywords) | Where-Object { $_ } | ForEach-Object { [string]$_ })
                    playbook = $(if (Test-Path (Join-Path $_.dir 'playbook.json')) { $_.dir } else { '' })
                    summary = $(if ($_.blurb) { [string]$_.blurb } else { $first.Substring(0, [math]::Min(200, $first.Length)) })
                    params = @(@($_.params) | Where-Object { $_ } | ForEach-Object { [ordered]@{ name = $_.name; description = [string]$_.description; required = [bool]$_.required; default = [string]$_.default; pattern = [string]$_.pattern } }) }
    })
    [IO.File]::WriteAllText($Path, (ConvertTo-Json @($rows) -Depth 6), (New-Object Text.UTF8Encoding($false)))
    $rows.Count
}
