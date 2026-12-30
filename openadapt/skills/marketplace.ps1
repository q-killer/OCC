<#
  marketplace.ps1 - search Facebook Marketplace in your own browser (signed in as you), with filters.
    marketplace.ps1 -Query "kayak"                                    near your Marketplace location (set on Facebook)
    marketplace.ps1 -Query "mig welder" -MaxPrice 300 -Days 7 -Sort newest
    marketplace.ps1 -Query "f-150" -City chicago -Miles 60 -MinPrice 5000 -Condition used_good
    marketplace.ps1 -Query "kayak" -WhatIf                            only print the link
  Why a link and not a scraper: Meta offers no API for Marketplace listings, and the "Marketplace API" services are
  scrapers that run through proxy networks against Facebook's terms. This builds the same search link the Marketplace
  page makes and opens it in your default browser, where you are already signed in: nothing logs in for you, nothing
  is collected in the background, nothing listens. The agent then reads the results from the screen like you would.
  -City: a Marketplace city slug (chicago, nyc, la ...) or the number in a Marketplace link; blank = your own
  Marketplace location. Small towns have no slug: use the nearest city, or set your location on Facebook.
  Prints the link, then one JSON line (the last line) for OCC.
#>
param(
    [Parameter(Mandatory = $true)][string]$Query,
    [string]$City = '',
    [string]$MinPrice = '',                            # dollars; blank or 0 = no limit
    [string]$MaxPrice = '',
    [string]$Miles = '',                               # radius; blank or 0 = Facebook's default (40 miles)
    [ValidateSet('', '1', '7', '30')][string]$Days = '',   # listed in the last day / week / month
    [ValidateSet('', 'best', 'newest', 'price_low', 'price_high', 'distance')][string]$Sort = '',
    [ValidateSet('', 'new', 'used_like_new', 'used_good', 'used_fair')][string]$Condition = '',
    [switch]$Exact,                                    # only titles with the exact words
    [switch]$WhatIf
)
$ErrorActionPreference = 'Stop'
$Query = $Query.Trim()
if (-not $Query) { throw 'Say what to search for (-Query).' }
$City = $City.Trim().ToLower()
if ($City -match '^(current|here|local|me|my|mine|home|default|none|any|blank)$') { $City = '' }   # "my location", not a city named that
if ($City -and $City -notmatch '^[a-z0-9]{2,40}$') { Write-Host "Ignoring '$City' (not a Marketplace city slug); using your own Marketplace location set on Facebook." -ForegroundColor Yellow; $City = '' }

function Get-Num([string]$v, [string]$name) {           # blank = 0; "$300" and "1,500" are fine; anything else is an error
    $t = ($v -replace '[\s$,]', '')
    if (-not $t) { return 0 }
    if ($t -notmatch '^\d{1,7}$') { throw "$name must be a whole number, not '$v'." }
    [int]$t
}
$minP = Get-Num $MinPrice 'MinPrice'; $maxP = Get-Num $MaxPrice 'MaxPrice'; $mi = Get-Num $Miles 'Miles'   # numbers, not text
if ($maxP -gt 0 -and $minP -gt $maxP) { throw "MinPrice ($minP) is above MaxPrice ($maxP)." }

$sortMap = @{ best = 'best_match'; newest = 'creation_time_descend'; price_low = 'price_ascend'; price_high = 'price_descend'; distance = 'distance_ascend' }
$q = [ordered]@{ query = $Query }
if ($minP -gt 0) { $q.minPrice = $minP }
if ($maxP -gt 0) { $q.maxPrice = $maxP }
if ($Days) { $q.daysSinceListed = $Days }
if ($Sort) { $q.sortBy = $sortMap[$Sort] }
if ($Condition) { $q.itemCondition = $Condition }
if ($mi -gt 0) { $q.radius = [int][math]::Round($mi * 1.609344) }   # Facebook takes kilometers
$q.exact = if ($Exact) { 'true' } else { 'false' }

$base = if ($City) { "https://www.facebook.com/marketplace/$City/search/" } else { 'https://www.facebook.com/marketplace/search/' }
$url = $base + '?' + (($q.GetEnumerator() | ForEach-Object { $_.Key + '=' + [uri]::EscapeDataString([string]$_.Value) }) -join '&')

Write-Host "Facebook Marketplace: $Query$(if ($City) { " near $City" })"
Write-Host $url
if (-not $WhatIf) {
    Start-Process $url
    Write-Host 'Opened in your browser. Results show as you, with your Marketplace location unless a city was given.'
    if (-not $City) { Write-Host 'If you are not signed in to Facebook there, it guesses the location (tested: San Francisco): sign in, or give a city.' }
}
[ordered]@{ ok = $true; query = $Query; city = $City; url = $url; opened = (-not $WhatIf) } | ConvertTo-Json -Compress
