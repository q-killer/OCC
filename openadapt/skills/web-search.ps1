<#
  web-search.ps1 - look something up on the web in your own browser and read the results, the way you would.
    web-search.ps1 -Query "vanilla eau de parfum"                   web results (Bing)
    web-search.ps1 -Query "vanilla eau de parfum" -Shopping yes     shopping results: products, prices, stores
    web-search.ps1 -Url https://www.example.com/page                read one page
  It opens the page in your default browser (your profile, your sign-ins), waits for it to load, reads the page's
  text and links through Windows UI Automation (what a screen reader gets), prints them, and closes the tab it
  opened (-Keep leaves it open). Nothing is fetched behind the browser's back, nothing is clicked or typed.
  Prices are what the page showed at that moment: say where and when when you pass them on.
#>
param(
    [string]$Query = '',
    [string]$Shopping = '',         # yes = shopping results
    [string]$Url = '',
    [int]$Lines = 160,
    [int]$WaitSeconds = 30,
    [switch]$Keep
)
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path $PSScriptRoot -Parent) 'logins.ps1')        # Get-BrowserUrl, $Browsers
Add-Type -AssemblyName System.Windows.Forms
if (-not ('OccFg' -as [type])) { Add-Type -Name OccFg -Namespace W -MemberDefinition '[DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow();' }

if ($Url) {
    if ($Url -notmatch '^https?://') { $Url = "https://$Url" }
    $target = $Url
} elseif ($Query.Trim()) {
    $q = [uri]::EscapeDataString($Query.Trim())
    $target = if ($Shopping -match '^(yes|y|true|1)$') { "https://www.bing.com/shop?q=$q" } else { "https://www.bing.com/search?q=$q" }
} else { throw 'Give -Query "what to look up" or -Url <page>.' }
$want = ([uri]$target).Host.ToLower() -replace '^www\.', ''
$word = if ($Query) { ($Query.Trim() -split '\s+')[0].ToLower() } else { '' }

$AEl = [System.Windows.Automation.AutomationElement]
$CT = [System.Windows.Automation.ControlType]
$TS = [System.Windows.Automation.TreeScope]
function Find-Page {
    foreach ($w in $AEl::RootElement.FindAll($TS::Children, [System.Windows.Automation.Condition]::TrueCondition)) {
        $proc = try { (Get-Process -Id $w.Current.ProcessId -ErrorAction Stop).ProcessName.ToLower() } catch { '' }
        if ($Browsers -notcontains $proc) { continue }
        $u = (Get-BrowserUrl $w).ToLower()
        $h = ($u -replace '^[a-z]+://', '' -replace '[/?#].*$', '' -replace '^www\.', '')
        if ($h -ne $want -and -not $h.EndsWith(".$want")) { continue }
        if ($word -and [uri]::UnescapeDataString($u) -notmatch [regex]::Escape($word)) { continue }
        return $w
    }
}
function Read-Page($w) {
    $cond = New-Object System.Windows.Automation.OrCondition(
        (New-Object System.Windows.Automation.PropertyCondition($AEl::ControlTypeProperty, $CT::Text)),
        (New-Object System.Windows.Automation.PropertyCondition($AEl::ControlTypeProperty, $CT::Hyperlink)))
    $text = New-Object System.Collections.Generic.List[string]; $links = New-Object System.Collections.Generic.List[string]
    foreach ($e in (Get-BrowserPage $w).FindAll($TS::Descendants, $cond)) {   # the tab in front only (logins.ps1)
        $n = ([string]$e.Current.Name).Trim() -replace '\s+', ' '
        $n = ($n -replace '\b(Product Image|Local Inventory Icon|delivery truck|Save to wishlist)\b\s*', '' `
                 -replace 'Star Rating: ([\d.]+) out of 5\. [\d.]+ \u00B7 ', 'rated $1, reviews: ').Trim()
        if ($n.Length -lt 2) { continue }
        if ($e.Current.ControlType -eq $CT::Hyperlink) {
            $vp = $null; $href = ''
            if ($e.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) { $href = [string]$vp.Current.Value }
            # ad and click-tracking redirects are no use to pass on; the page's own links are
            if ($n.Length -ge 12 -and $href -match '^https?://' -and $href -notmatch '^https?://(www\.)?bing\.com/(aclick|ck/a)|doubleclick|googleadservices') { $links.Add("$n -> $href") }
        }
        if ($text.Count -eq 0 -or $text[$text.Count - 1] -ne $n) { $text.Add($n) }
    }
    @{ text = $text; links = $links }
}

Start-Process $target
Write-Host "Opened $target"
$start = Get-Date; $page = $null; $last = -1; $w = $null
while (((Get-Date) - $start).TotalSeconds -lt $WaitSeconds) {
    Start-Sleep -Seconds 2
    if (-not $w) { $w = Find-Page; if (-not $w) { continue } }
    $page = Read-Page $w
    if ($page.text.Count -ge 15 -and $page.text.Count -eq $last) { break }   # loaded: nothing new since the last read
    $last = $page.text.Count
}
if (-not $w) { throw "The page didn't come up in a browser within $WaitSeconds seconds." }
$title = $w.Current.Name
Write-Host "Page: $title  (read $(Get-Date -Format 'yyyy-MM-dd HH:mm'))"
Write-Host ''
if ($target -match 'bing\.com/shop') {
    # Shopping: the products first, one short line each (name | price | store), so they survive being summarized
    $seen = @{}; $top = foreach ($l in $page.text) {
        if ($l -notmatch '^(?:(?:SALE|CURBSIDE|Special Offer|Sponsored|NEW|\d+ % price drop)\s+)*(?<name>[^$]{6,}?)\s*(?<price>\$[\d,]+(?:\.\d\d)?)(?:\s+\$[\d,]+(?:\.\d\d)?)?\s+(?<store>[^$]+?)(?:\s+rated\b.*|\s+Free shipping.*)?$') { continue }
        $name = $matches.name.Trim(' ', '.', [char]0x2026); $store = $matches.store.Trim()
        if ($name -match '^(Shop |Showing |Sort by)' -or $store.Length -gt 40) { continue }
        $k = "$name|$($matches.price)"; if ($seen[$k]) { continue }; $seen[$k] = 1
        "$name | $($matches.price) | $store"
    }
    if ($top) { Write-Host 'PRODUCTS (name | price | store):'; $top | Select-Object -First 15 | ForEach-Object { Write-Host "  $_" }; Write-Host '' }
}
$page.text | Select-Object -First $Lines | ForEach-Object { Write-Host $_ }
if ($page.text.Count -gt $Lines) { Write-Host "... ($($page.text.Count - $Lines) more lines not shown)" }
if ($page.links.Count) {
    Write-Host ''; Write-Host 'LINKS (text -> address):'
    $page.links | Select-Object -Unique | Select-Object -First 40 | ForEach-Object { Write-Host "  $_" }
}
if ($target -match 'bing\.com/shop') {
    Write-Host ''
    Write-Host 'To link a product from these results: https://www.bing.com/shop?q=<the product name, spaces as +> (the store links here are ad redirects).'
}
if (-not $Keep) {
    # close the tab this opened: through the tab strip's Close button when it is still this window's tab in front (works
    # with the browser in the background, as in a run), else Ctrl+W if it is the window in front. Left open, the tabs
    # piled up run after run (17 of them by 2026-12-16).
    $mine = (Find-Page)
    $doc = if ($mine) { (Get-BrowserPage $mine).Current.Name } else { '' }
    if ($mine -and $doc -and (Close-BrowserTab $mine $doc)) { }
    elseif ($mine -and [W.OccFg]::GetForegroundWindow() -eq [IntPtr]$mine.Current.NativeWindowHandle) { [System.Windows.Forms.SendKeys]::SendWait('^w') }
    else { Write-Host '(left the tab open: it is no longer the one in front)' }
}
