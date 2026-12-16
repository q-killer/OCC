<#
  flight-search.ps1 - look up flights on Skiplagged in your own browser and list the cheapest, the way you would.
    flight-search.ps1 -From CHI -To NYC -Depart 2027-01-15                      one way
    flight-search.ps1 -From ORD -To DEN -Depart 2027-02-03 -Return 2027-02-06 -Adults 2 -MaxPrice 400
    flight-search.ps1 ... -NotifyBelow 150      also send a notice when the cheapest is at or under $150 (for a schedule)
  It opens the search page in your default browser, waits for the results, reads them off the page (Windows UI
  Automation: the same text a screen reader gets), and prints the cheapest flights. It also saves them in
  logs\flights\ and remembers the cheapest price per search, so a scheduled run can say when it dropped.
  It never books: the page stays open, and you press Select (and Book) yourself and enter your own details.
  "Skiplagging" fares are hidden-city tickets: you get off at the connection, so carry-on only, no checked bags,
  one-way only, and the airline can cancel the rest of an itinerary if you skip a leg. They are flagged.
#>
param(
    [Parameter(Mandatory)][string]$From,            # airport or city code: ORD, MDW, CHI (all Chicago airports)
    [Parameter(Mandatory)][string]$To,
    [Parameter(Mandatory)][string]$Depart,          # yyyy-mm-dd
    [string]$Return = '',                           # yyyy-mm-dd for a round trip; blank = one way
    [string]$Adults = '1',
    [double]$MaxPrice = 0,                          # 0 = no limit
    [ValidateSet('yes', 'no', '')][string]$Skiplagging = 'yes',   # include hidden-city fares
    [double]$NotifyBelow = 0,                       # 0 = no notice
    [int]$Top = 8,
    [int]$WaitSeconds = 45,
    [string]$TextFile = '',                         # testing: parse saved page text (one item per line) instead of a browser
    [string]$OutDir = (Join-Path $PSScriptRoot '..\logs\flights')
)
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
. (Join-Path $Root 'notify.ps1')
. (Join-Path $Root 'logins.ps1')        # Get-BrowserPage: read the tab in front, not every open tab
New-Item -ItemType Directory -Force $OutDir | Out-Null
$OutDir = (Resolve-Path $OutDir).Path

$From = $From.Trim().ToUpper(); $To = $To.Trim().ToUpper()
foreach ($c in $From, $To) { if ($c -notmatch '^[A-Z]{3}$') { throw "'$c' isn't an airport or city code (3 letters, like ORD or CHI)." } }
foreach ($d in @($Depart) + @($Return | Where-Object { $_ })) {
    $dt = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($d, 'yyyy-MM-dd', $null, 'None', [ref]$dt)) { throw "'$d' isn't a date like 2027-01-15." }
    if ($dt -lt (Get-Date).Date) { throw "$d is in the past." }
}
if ($Return -and [datetime]$Return -lt [datetime]$Depart) { throw 'The return date is before the departure.' }
$n = 1; if (-not [int]::TryParse("$Adults", [ref]$n) -or $n -lt 1 -or $n -gt 9) { $n = 1 }
$url = "https://skiplagged.com/flights/$From/$To/$Depart$(if ($Return) { "/$Return" })$(if ($n -gt 1) { "?adults=$n" })"
$trip = "$From to $To, $Depart$(if ($Return) { " - $Return (round trip)" } else { ' (one way)' }), $n traveler$(if ($n -gt 1) { 's' })"

# ---- read the page --------------------------------------------------------------------------------------------
function Get-PageText {
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
    $AE = [System.Windows.Automation.AutomationElement]
    $start = Get-Date
    Start-Process $url                               # your default browser, your own session
    Write-Host "Opened $url"
    Write-Host 'Waiting for the results ...' -NoNewline
    $CT = [System.Windows.Automation.ControlType]
    $textCond = New-Object System.Windows.Automation.OrCondition(      # text, plus buttons ("Select" ends each result)
        (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $CT::Text)),
        (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $CT::Button)))
    while (((Get-Date) - $start).TotalSeconds -lt $WaitSeconds) {
        Start-Sleep -Seconds 3; Write-Host '.' -NoNewline
        $win = $AE::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition) |
               Where-Object { $_.Current.Name -match 'Skiplagged' -and $_.Current.Name -match "\b$From\b.*\b$To\b" } | Select-Object -First 1
        if (-not $win) { continue }
        $lines = @((Get-BrowserPage $win).FindAll([System.Windows.Automation.TreeScope]::Descendants, $textCond) | ForEach-Object { ([string]$_.Current.Name).Trim() } | Where-Object { $_ })
        if ($lines -match '^\d[\d,]* flights? found$|^No flights' ) { Write-Host ' ok'; return $lines }
    }
    Write-Host ''
    throw "The results didn't appear within $WaitSeconds seconds. The page is open: look there, or run it again."
}

# ---- turn the page's text into flights --------------------------------------------------------------------------
# Each result reads (in page order): [Skiplagging (dot) Save $N] [Cheapest] 5:14 PM, MDW, [Flight stop ATL ...], 12:24 AM,
# [+1], EWR, [final city if hidden-city], [Price history], Nonstop|1 Stop, 6h 10 min, [$was] $price, then the button
# "Select flight from MDW at 5:14 PM to EWR at 12:24 AM[. Skiplagging: you get off at EWR; the ticket continues to FLL.]
# Frontier Airlines $129" (older pages: just "Select"), then the airline.
function ConvertFrom-PageText([string[]]$lines) {
    $start = [array]::FindIndex([string[]]$lines, [Predicate[string]] { param($l) $l -match '^Choose (departing|return) flight$' })
    $out = New-Object System.Collections.Generic.List[object]
    $blk = New-Object System.Collections.Generic.List[string]
    $time = '\d{1,2}:\d{2}\s?[AP]M'
    for ($i = $start + 1; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        if ($l -notmatch '^Select$|^Select flight from ') { $blk.Add($l); continue }
        $b = $blk.ToArray(); $blk.Clear()
        $airline = if ($i + 1 -lt $lines.Count) { $lines[$i + 1] } else { '' }
        $i++                                                     # the airline line
        $f = [ordered]@{ price = $null; was = $null; depart = ''; arrive = ''; nextday = $false; from = ''; via = ''; to = ''
                         ticketTo = ''; stops = ''; duration = ''; skiplag = $false; saves = 0; airline = $airline }
        # what the block says
        $saveAt = -1; $dollars = @()
        for ($k = 0; $k -lt $b.Count; $k++) {
            $x = $b[$k]
            if ($x -match 'Skiplagging\W+Save') { $f.skiplag = $true; $saveAt = $k; if ($x -match '\$([\d,]+)') { $f.saves = [double]($matches[1] -replace ',') } ; continue }
            if ($x -match '^\$([\d,]+)\+?$') {
                if ($k -eq $saveAt + 1 -and $saveAt -ge 0 -and -not $f.saves) { $f.saves = [double]($matches[1] -replace ','); continue }
                $dollars += [double]($matches[1] -replace ',')
            }
            elseif ($x -match '^(Nonstop|\d+ Stops?)$') { $f.stops = $x }
            elseif ($x -match '^\d+h( \d+ min)?$|^\d+ min$') { if (-not $f.duration) { $f.duration = $x } }
            elseif ($x -match '^\+\d?$') { $f.nextday = $true }
        }
        $times = @($b | Where-Object { $_ -match "^$time$" })
        $t1 = if ($times.Count -ge 1) { [array]::IndexOf($b, $times[0]) } else { -1 }
        $t2 = if ($times.Count -ge 2) { [array]::IndexOf($b, $times[1]) } else { -1 }
        if ($t1 -ge 0 -and $t2 -gt $t1) {
            $f.depart = $times[0]; $f.arrive = $times[1]
            $seg = if ($t2 -gt $t1 + 1) { @($b[($t1 + 1)..($t2 - 1)]) } else { @() }
            $mid = @($seg | ForEach-Object { if ($_ -match '^(?:Flight stop )?([A-Z]{3})\b') { $matches[1] } })
            if ($mid.Count) { $f.from = $mid[0] }
            if ($mid.Count -gt 1) { $f.via = $mid[1..($mid.Count - 1)] -join ' ' }
            $after = @(); for ($k = $t2 + 1; $k -lt $b.Count; $k++) {
                if ($b[$k] -match '^(Nonstop|\d+ Stops?)$|^\$') { break }
                if ($b[$k] -match '^([A-Z]{3})\b') { $after += $matches[1] }
            }
            if ($after.Count) { $f.to = $after[0] }
            if ($after.Count -gt 1) { $f.ticketTo = $after[1] }
        }
        if ($dollars.Count) { $f.price = $dollars[-1]; if ($dollars.Count -ge 2 -and $dollars[0] -gt $dollars[-1]) { $f.was = $dollars[0] } }
        # the button says it plainly; it wins where it is there
        if ($l -match "^Select flight from ([A-Z]{3}) at ($time) to ([A-Z]{3}) at ($time)(?:\. Skiplagging: you get off at ([A-Z]{3}); the ticket continues to ([A-Z]{3})\.)?\s+(.*?)\s*\`$([\d,]+)") {
            $f.from = $matches[1]; $f.depart = $matches[2]; $f.to = $matches[3]; $f.arrive = $matches[4]
            if ($matches[5]) { $f.skiplag = $true; $f.to = $matches[5]; $f.ticketTo = $matches[6] }
            if ($matches[7] -and -not $f.airline) { $f.airline = $matches[7] }
            $f.price = [double]($matches[8] -replace ',')
        }
        if ($null -ne $f.price -and $f.depart) { $out.Add([pscustomobject]$f) }
    }
    return $out.ToArray()
}

$lines = if ($TextFile) { @(Get-Content $TextFile -Encoding UTF8 | ForEach-Object { $_.Trim() } | Where-Object { $_ }) } else { Get-PageText }
if (-not $TextFile) { $lines | Set-Content (Join-Path $OutDir 'last-page.txt') -Encoding UTF8 }   # what was read, for checking
$found = [string]($lines | Where-Object { $_ -match '^\d[\d,]* flights? found$' } | Select-Object -First 1)
$all = @(ConvertFrom-PageText $lines)
$list = @($all | Where-Object { ($MaxPrice -le 0 -or $_.price -le $MaxPrice) -and ($Skiplagging -ne 'no' -or -not $_.skiplag) } | Sort-Object price)

Write-Host ''
Write-Host "Skiplagged: $trip$(if ($found) { "  ($found; the page shows the first few)" })" -ForegroundColor Cyan
if (-not $list) {
    Write-Host $(if ($all) { "None of the $($all.Count) shown fits your limits (max price $MaxPrice, skiplagging $Skiplagging)." } else { 'No flights could be read off the page. It is still open: look there.' }) -ForegroundColor Yellow
} else {
    $i = 0
    foreach ($f in $list | Select-Object -First $Top) {
        $i++
        $route = "$($f.from)$(if ($f.via) { " via $($f.via)" }) -> $($f.to)$(if ($f.ticketTo) { "  (ticket continues to $($f.ticketTo))" })"
        $cost = '${0:N0}' -f $f.price + $(if ($f.was) { ' (was ${0:N0})' -f $f.was } else { '' }) + $(if ($n -gt 1) { " for $n" } else { '' })
        Write-Host ("{0,2}. {1,-22} {2} - {3}{4}  {5}, {6}  {7}" -f $i, $cost, $f.depart, $f.arrive, $(if ($f.nextday) { ' +1' } else { '' }), $f.stops, $f.duration, $f.airline)
        Write-Host ("    {0}{1}" -f $route, $(if ($f.skiplag) { "   SKIPLAGGING (hidden city, saves `${0:N0}): get off at $($f.to); carry-on only, one way" -f $f.saves } else { '' })) -ForegroundColor $(if ($f.skiplag) { 'Yellow' } else { 'Gray' })
    }
    if ($Return) { Write-Host "Prices are for the whole round trip with the cheapest return; pick the return on the page." -ForegroundColor DarkGray }
}

# ---- keep a record; tell me if it got cheaper ---------------------------------------------------------------
$key = "$From-$To-$Depart$(if ($Return) { "-$Return" })-x$n"
$stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm')
$csv = Join-Path $OutDir "$key.csv"
$list | Select-Object @{ n = 'checked'; e = { $stamp } }, price, was, depart, arrive, nextday, from, via, to, ticketTo, stops, duration, skiplag, saves, airline |
    Export-Csv $csv -NoTypeInformation -Encoding UTF8 -Append
$histFile = Join-Path $OutDir 'history.jsonl'
$last = $null
if (Test-Path $histFile) { $last = Get-Content $histFile -Encoding UTF8 | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } } | Where-Object { $_.key -eq $key } | Select-Object -Last 1 }
$best = if ($list) { $list[0].price } else { $null }
if ($null -ne $best) {
    Add-Content $histFile (([ordered]@{ key = $key; checked = $stamp; cheapest = $best; url = $url } | ConvertTo-Json -Compress)) -Encoding UTF8
    $prev = 0.0
    if ($last -and [double]::TryParse([string]$last.cheapest, [ref]$prev) -and $prev -gt 0) {
        $d = $best - $prev
        if ($d -ne 0) { Write-Host ("Cheapest is {0} by `${1:N0} since {2} (was `${3:N0})." -f $(if ($d -lt 0) { 'DOWN' } else { 'up' }), [math]::Abs($d), $last.checked, $prev) -ForegroundColor $(if ($d -lt 0) { 'Green' } else { 'DarkGray' }) }
    }
    if ($NotifyBelow -gt 0 -and $best -le $NotifyBelow) {
        $f = $list[0]
        $null = Send-Notice -Title "Flight under `$$NotifyBelow" -Body ("$trip`n`$$best $($f.airline) $($f.depart) $($f.from)->$($f.to)$(if ($f.skiplag) { ' (skiplagging)' })`n$url")
        Write-Host "Notice sent: cheapest `$$best is at or under `$$NotifyBelow." -ForegroundColor Green
    }
}
Write-Host "Saved: $csv"
Write-Host "To book: on the open page press Select on a flight$(if ($Return) { ' and on a return' }), check the trip summary, then book there yourself. OCC never enters payment details." -ForegroundColor DarkGray
