<#
  deal-detail.ps1 - for the cheapest N deals found by deal-watch, open each deal page
  (/f/... pages, which Slickdeals' robots.txt does not disallow), pull the sentences that talk
  about subscriptions, plans or trials, and judge whether the key feature needs a paid plan.

  The judgment comes from the local model when available (answering ONLY from the page text,
  with a quoted phrase as evidence); otherwise from keyword rules. Either way it reflects what
  the deal post says - confirm on the maker's site before buying.
#>
param(
    [Parameter(Mandatory)][string]$Query,
    [double]$MaxPrice = 0,
    [int]$Count = 8,
    [string]$Feature = 'bird species identification / AI features',
    [string]$OutDir = (Join-Path $PSScriptRoot '..\logs\deals'),
    [string]$PagesDir                     # testing: read saved pages (<thread-id>.html) instead of fetching
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $OutDir | Out-Null
$OutDir = (Resolve-Path $OutDir).Path
$slug = ($Query.ToLower() -replace '[^a-z0-9]+', '-').Trim('-')
$csv  = Join-Path $OutDir "deals-$slug.csv"
if ($Count -lt 1 -or $Count -gt 10) { $Count = 8 }          # stay polite: never more than 10 pages

# ---- get the candidate list (reuses deal-watch's hourly-limited results) -------------
if (-not (Test-Path $csv)) {
    Write-Host 'No saved results yet - checking Slickdeals first.'
    & (Join-Path $PSScriptRoot 'deal-watch.ps1') -Query $Query -MaxPrice $MaxPrice -OutDir $OutDir
}
if (-not (Test-Path $csv)) { throw "No deals found for '$Query'." }
# Merge reposts of the same product: same brand (first word of the cleaned title) at about the same price.
# Keeps the newest post. Heuristic - it can't tell two different models from one brand at the same price.
function Get-ProductKey($row) {
    $t = $row.Title -replace '^\s*\$[\d.,]+\*?\s*[|:]\s*', '' -replace '^(amazon|walmart|woot!?|target)\s*[-:|]\s*', ''
    $brand = (($t.ToLower() -split '[^a-z0-9]+') | Where-Object { $_ } | Select-Object -First 1)
    "$brand|$([math]::Round([double]$row.Price))"
}
$inRange = @(Import-Csv $csv | Where-Object { $_.Price -and ($MaxPrice -le 0 -or [double]$_.Price -le $MaxPrice) })
$unique  = @($inRange | Sort-Object Posted -Descending | Group-Object { Get-ProductKey $_ } | ForEach-Object {
    # keep the newest post, but remember up to 2 post links so evidence on an older repost isn't lost
    $first = $_.Group[0]
    $first | Add-Member -NotePropertyName Links -NotePropertyValue @($_.Group | Select-Object -First 2 | ForEach-Object { $_.Link }) -Force
    $first })
if ($unique.Count -lt $inRange.Count) { Write-Host "Merged $($inRange.Count - $unique.Count) repost(s) of the same product." }
$cands = @($unique | Sort-Object { [double]$_.Price } | Select-Object -First $Count)
$skipped = $unique.Count - $cands.Count
if ($skipped -gt 0) { Write-Host "Note: $skipped more deal(s) in range not checked (raise the count, max 10, or lower the price limit)." -ForegroundColor Yellow }
if ($cands.Count -eq 0) { Write-Host "No saved deals for '$Query'$(if ($MaxPrice) { " under `$$MaxPrice" })."; return }
Write-Host "Checking the $($cands.Count) cheapest$(if ($MaxPrice) { " under `$$MaxPrice" }) for whether $Feature needs a subscription..." -ForegroundColor Cyan

# ---- helpers ----------------------------------------------------------------------------
function Get-PageText([string]$link) {
    if ($PagesDir) {
        $tid = if ($link -match '/f/(\d+)') { $Matches[1] } else { 'x' }
        $html = Get-Content (Join-Path $PagesDir "$tid.html") -Raw
    } else {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $html = (Invoke-WebRequest $link -UseBasicParsing -TimeoutSec 30 `
                    -Headers @{ 'User-Agent' = 'fieldkit-deal-watch/0.1 (personal use)' }).Content
    }
    $t = $html -replace '(?is)<(script|style|noscript)[^>]*>.*?</\1>', ' '
    $t = $t -replace '(?s)<[^>]+>', ' '
    $t = [System.Net.WebUtility]::HtmlDecode($t)
    ($t -replace '\s+', ' ').Trim()
}

$kw = 'subscri|cloud (service|plan|storage)|membership|premium|\bplan\b|trial|monthly|/mo\b|per month|lifetime|no fee|free (ai|forever)|without (a )?subscription|paywall'
function Get-Snippets([string]$text) {
    $sentences = $text -split '(?<=[.!?])\s+'
    @($sentences | Where-Object { $_ -match $kw -and $_.Length -lt 400 } | Select-Object -Unique -First 8)
}

function Invoke-RuleJudge([string[]]$snips) {
    # Paid and free signals are scored separately; a page with both is reported as "mixed".
    $paid = '\$\s?\d+(\.\d{1,2})?\s*(/|per|a)\s*(mo|month|yr|year)|monthly fee|(?<!no )(?<!without )subscription (is )?(needed|required)|requires? (a )?(paid )?subscription|cloud (service )?subscription|locked behind|(monthly|annual|yearly) (or (monthly|annual|yearly) )?subscription'
    $free = 'no subscription|subscription[- ]free|without (a )?subscription|without (having to )?pay(ing)? (for )?(a )?subscription|no monthly fee|free for life|lifetime free|free lifetime|free forever|lifetime ai'
    $p = @($snips | Where-Object { $_ -match $paid } | Select-Object -First 1)
    $f = @($snips | Where-Object { $_ -match $free } | Select-Object -First 1)
    if ($p.Count -and $f.Count) { return @{ verdict = 'mixed - read the post'; evidence = "$($p[0]) | $($f[0])" } }
    if ($p.Count) { return @{ verdict = 'yes'; evidence = $p[0] } }
    if ($f.Count) { return @{ verdict = 'no'; evidence = $f[0] } }
    $t = @($snips | Where-Object { $_ -match 'trial' } | Select-Object -First 1)
    if ($t.Count) { return @{ verdict = 'trial, then likely paid'; evidence = $t[0] } }
    @{ verdict = 'unclear'; evidence = '' }
}

function Invoke-ModelJudge([string]$title, [string[]]$snips) {
    if (-not $env:FK_OLLAMA -or $snips.Count -eq 0) { return $null }
    $schema = @{ type = 'object'; required = @('verdict', 'evidence')
                 properties = @{ verdict = @{ type = 'string'; enum = @('yes', 'no', 'trial, then likely paid', 'unclear') }
                                 evidence = @{ type = 'string' } } }
    $prompt = @"
Product: $title
Question: does $Feature require a paid subscription?
Answer ONLY from the excerpts below. If they don't say, answer 'unclear'.
'evidence' must be a phrase copied from the excerpts (max 20 words), or empty.
Excerpts:
- $($snips -join "`n- ")
"@
    $body = @{ model = $env:FK_MODEL; stream = $false; think = $false; format = $schema
               options = @{ temperature = 0; num_ctx = 4096 }
               messages = @(@{ role = 'user'; content = $prompt }) } | ConvertTo-Json -Depth 8
    try {
        $r = Invoke-RestMethod -Method Post -Uri "$env:FK_OLLAMA/api/chat" -ContentType 'application/json' `
                               -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 120
        $j = $r.message.content | ConvertFrom-Json
        # trust but verify: evidence must actually appear in the excerpts, or it's dropped
        if ($j.evidence -and (($snips -join ' ').ToLower()).IndexOf(([string]$j.evidence).ToLower().Trim(' .')) -lt 0) { $j.evidence = '' ; if ($j.verdict -ne 'unclear') { $j.verdict = "$($j.verdict) (unquoted)" } }
        @{ verdict = $j.verdict; evidence = $j.evidence; how = 'model' }
    } catch { $null }
}

# ---- check each deal ----------------------------------------------------------------
$pagesLeft = 12                                            # hard cap on page fetches per run
$results = foreach ($c in $cands) {
    try {
        $snips = @()
        foreach ($l in @($c.Links)) {
            if ($pagesLeft -le 0) { break }
            $snips += Get-Snippets (Get-PageText $l); $pagesLeft--
            if (-not $PagesDir) { Start-Sleep -Seconds 3 }  # polite pacing between page fetches
        }
        $snips = @($snips | Select-Object -Unique -First 10)
        $j = Invoke-ModelJudge $c.Title $snips
        if (-not $j) { $j = Invoke-RuleJudge $snips; $j.how = 'rules' }
    } catch {
        $j = @{ verdict = 'could not read page'; evidence = $_.Exception.Message; how = '-' }
    }
    [pscustomobject]@{
        Price        = [double]$c.Price
        Subscription = $j.verdict
        Evidence     = $(if ($j.evidence) { ([string]$j.evidence).Substring(0, [math]::Min(140, ([string]$j.evidence).Length)) } else { '' })
        Title        = $c.Title.Substring(0, [math]::Min(70, $c.Title.Length))
        Judged       = $j.how
        Link         = $c.Link
    }
}

# No-subscription first, then trial/mixed/unclear, then subscription required; cheapest first within each.
$rank = @{ 'no' = 0; 'trial, then likely paid' = 2; 'mixed - read the post' = 2; 'unclear' = 3; 'yes' = 4 }
$results = @($results | Sort-Object { $r = $rank[($_.Subscription -replace ' \(unquoted\)$', '')]; if ($null -eq $r) { 5 } else { $r } }, Price)
$results | Format-Table Price, Subscription, Title, Evidence -AutoSize -Wrap | Out-String -Width 220 | Write-Host
$enc = { param($s) [System.Net.WebUtility]::HtmlEncode([string]$s) }
$rows = ($results | ForEach-Object {
    "<tr><td>`$$($_.Price)</td><td><b>$(& $enc $_.Subscription)</b></td><td><a href=""$(& $enc $_.Link)"">$(& $enc $_.Title)</a></td><td><i>$(& $enc $_.Evidence)</i></td><td>$(& $enc $_.Judged)</td></tr>"
}) -join "`n"
$htmlF = Join-Path $OutDir "deals-$slug-subscriptions.html"
@"
<!DOCTYPE html><html><head><meta charset="utf-8"><title>Subscription check: $(& $enc $Query)</title>
<style>body{font:15px system-ui,sans-serif;margin:24px}td,th{padding:6px 10px;border-bottom:1px solid #ddd;text-align:left;vertical-align:top}</style></head>
<body><h2>Does $(& $enc $Feature) need a subscription?</h2>
<p>$(& $enc $Query) - checked $(Get-Date -Format 'yyyy-MM-dd HH:mm'). Based on the text of each Slickdeals post; confirm on the maker's site before buying.</p>
<table><tr><th>Price</th><th>Subscription?</th><th>Deal</th><th>Evidence (quoted)</th><th>Judged by</th></tr>
$rows
</table></body></html>
"@ | Set-Content $htmlF -Encoding UTF8
Write-Host "Saved: $htmlF"
