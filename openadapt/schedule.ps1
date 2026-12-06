<#
  schedule.ps1 - run a taught task on a schedule, as you (no admin/root): Windows Task Scheduler, macOS launchd
  (~/Library/LaunchAgents), Linux crontab. Runs only while you're signed in.
    .\schedule.ps1 -Journey update-billing -Values '{"customer":"Acme"}' -At 08:00 -Days Mon,Tue,Wed,Thu,Fri
    .\schedule.ps1 -Journey deal-watch -Values '{"query":"webcam","max_price":"60"}' -At 07:30          (daily)
    .\schedule.ps1 -List
    .\schedule.ps1 -Remove update-billing
  Each run replays the task with exactly these values (no model in the loop) and is skipped, and logged, unless the
  task has earned 'auto' on the trust ladder (trust.ps1). The schedule points at this folder's current drive letter.
#>
[CmdletBinding(DefaultParameterSetName = 'add')]
param(
    [Parameter(ParameterSetName = 'add', Mandatory)][string]$Journey,
    [Parameter(ParameterSetName = 'add')][string]$Values = '{}',
    [Parameter(ParameterSetName = 'add')][ValidatePattern('^\d{1,2}:\d{2}$')][string]$At = '08:00',
    [Parameter(ParameterSetName = 'add')][ValidateSet('Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun')][string[]]$Days,
    [Parameter(ParameterSetName = 'add')][string]$Name,
    [Parameter(ParameterSetName = 'list', Mandatory)][switch]$List,
    [Parameter(ParameterSetName = 'remove', Mandatory)][string]$Remove
)
$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot
$SchedDir = Join-Path $Root 'schedules'
. (Join-Path $Root 'platform.ps1')

if ($List) {
    $t = @(Get-KitSchedules)
    if (-not $t) { Write-Host 'No scheduled tasks.' }
    else {
        $t | ForEach-Object { Write-Host ("{0,-24} {1,-22} {2}" -f $_.Name, $_.Journey, $(if ($_.Broken) { 'BROKEN: the kit moved since this was made - remove it and schedule it again' } elseif ($_.Next) { "next: $($_.Next)" })) -ForegroundColor $(if ($_.Broken) { 'Yellow' } else { 'Gray' }) }
    }
    return
}
if ($Remove) {
    Unregister-KitSchedule $Remove
    $f = Join-Path $SchedDir "$Remove.json"; if (Test-Path $f) { Remove-Item $f }
    Write-Host "Removed schedule '$Remove'."; return
}

# ---- add ----
$jdir = Get-ChildItem (Join-Path $Root 'journeys') -Directory | Where-Object {
    $f = Join-Path $_.FullName 'journey.json'; (Test-Path $f) -and ((Get-Content $f -Raw | ConvertFrom-Json).id -eq $Journey) } | Select-Object -First 1
if (-not $jdir) { throw "No task with id '$Journey'. The ids are the 'id' line in each journeys\*\journey.json." }
$j = Get-Content (Join-Path $jdir.FullName 'journey.json') -Raw | ConvertFrom-Json
$vals = $Values | ConvertFrom-Json                        # fails here, not at 8am, if the JSON is broken
foreach ($p in @($j.params) | Where-Object { $_ -and $_.required }) {
    $v = [string]$vals.($p.name)
    if (-not $v) { throw "Missing a value for '$($p.name)' ($($p.description))." }
    if ($p.pattern -and $v -notmatch $p.pattern) { throw "'$v' isn't a valid $($p.name)." }
}
if (-not $Name) { $Name = $Journey }
$Name = $Name -replace '[^\w .-]', ''
New-Item -ItemType Directory -Force $SchedDir | Out-Null
$vf = Join-Path $SchedDir "$Name.json"
[IO.File]::WriteAllText($vf, ($vals | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))

Register-KitSchedule -Name $Name -Journey $Journey -ValuesFile $vf -At $At -Days $Days -Description "Open Cruise Control: $($j.title). Values in $vf"

. (Join-Path $Root 'trust.ps1')
$set2 = if (Test-Path (Join-Path $Root 'settings.json')) { Get-Content (Join-Path $Root 'settings.json') -Raw | ConvertFrom-Json }
$tr = Get-TrustLevel -Journey $j -LogFile (Join-Path $Root 'logs\journeys.jsonl') -Settings $set2
Write-Host "Scheduled '$($j.title)' as '$Name': $(if ($Days) { $Days -join ',' } else { 'daily' }) at $At." -ForegroundColor Green
Write-Host "  Values: $vf"
if ($tr.Level -ne 'auto' -and ((Test-TaughtReplay $j) -or $j.risk -ne 'read')) {
    Write-Host "  Note: this task is at '$($tr.Level)' ($($tr.Next)). Scheduled runs are skipped, and logged, until it reaches 'auto'." -ForegroundColor Yellow
}
Write-Host "  Runs from $Root - if the stick gets a different drive letter or the folder is renamed, schedule it again."
