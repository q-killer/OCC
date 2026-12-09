<#
  trends.ps1 - Google Trends both ways: what's trending in a place, and where a term is searched most.
    trends.ps1 -Mode now -Geo Indiana                          trending searches in Indiana, last 24 hours
    trends.ps1 -Mode where -Term "air fryer" -Geo US -By state  where "air fryer" is searched most, by state
    trends.ps1 -Mode where -Term "air fryer" -Geo US-IN -By city
    trends.ps1 -Mode related -Term "air fryer" -Geo US-IN       top and rising searches that go with it
    trends.ps1 -Mode over-time -Term "air fryer,instant pot" -When 5y
    trends.ps1 -Mode place -Term Chicago                       a place's Trends code
  Code: skills\trends.py on trendspy (MIT). Plain HTTPS to trends.google.com from the kit Python, no browser, no
  account, nothing listening. trendspy is added to the kit Python the first time (no admin). Results also go to
  logs\trends\<time>-<mode>.json. Numbers are Google's relative interest (0-100), not search counts.
#>
param(
    [ValidateSet('now', 'where', 'related', 'over-time', 'place')][string]$Mode = 'now',
    [string]$Term = '',
    [string]$Geo = '',
    [string]$By = '',
    [string]$When = '',
    [int]$Hours = 24,
    [int]$Top = 25
)
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
. (Join-Path $Root 'llm.ps1')
$py = Get-KitPython
if (-not $py) { throw 'No kit Python. Run openadapt\setup-openadapt.ps1 first.' }

& { $ErrorActionPreference = 'Continue'; & $py -c "import trendspy" 2>$null }
if ($LASTEXITCODE -ne 0) {
    Write-Host 'Adding trendspy (Google Trends) to the kit Python, once ...' -ForegroundColor DarkGray
    & { $ErrorActionPreference = 'Continue'; & $py -m pip install --no-warn-script-location --disable-pip-version-check -q trendspy 2>&1 | ForEach-Object { "$_" } }
    if ($LASTEXITCODE -ne 0) { throw 'Could not install trendspy into the kit Python (no internet, or pip is blocked).' }
}

$a = @('-X', 'utf8', (Join-Path $PSScriptRoot 'trends.py'), $Mode)
if ($Term.Trim()) { $a += $Term.Trim() }
if ($Geo.Trim()) { $a += @('--geo', $Geo.Trim()) }
if ($By.Trim()) { $a += @('--by', $By.Trim()) }
if ($When.Trim()) { $a += @('--when', $When.Trim()) }
$a += @('--hours', "$Hours", '--top', "$Top")

$o = & { $ErrorActionPreference = 'Continue'; & $py @a 2>&1 | ForEach-Object { "$_" } }
$code = $LASTEXITCODE
$json = @($o | Where-Object { $_ -match '^\{"ok"' }) | Select-Object -Last 1
$o | Where-Object { $_ -notmatch '^\{"ok"' } | ForEach-Object { Write-Host $_ }
if ($json) {
    $dir = Join-Path $Root 'logs/trends'
    New-Item -ItemType Directory -Force $dir | Out-Null
    $file = Join-Path $dir ((Get-Date -Format 'yyyyMMdd-HHmmss') + "-$Mode.json")
    Set-Content -LiteralPath $file -Value $json -Encoding UTF8
    Write-Host "Saved: $file" -ForegroundColor DarkGray
}
if ($code -ne 0 -or -not $json) {
    $err = if ($json) { ($json | ConvertFrom-Json).error } else { ($o | Select-Object -Last 3) -join ' ' }
    throw "Google Trends: $err"
}
