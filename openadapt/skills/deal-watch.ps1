<#
  deal-watch.ps1 - check deal sites for a product through their RSS feeds (sources in deal-sources.json).
  Read-only. No browser, no login. Each feed is fetched at most once an hour (cached), with a pause between sites.

  Output: prints matching deals (newest first, NEW since last check marked) and writes
          deals-<query>.html + .csv into -OutDir.
#>
param(
    [Parameter(Mandatory)][string]$Query,
    [double]$MaxPrice = 0,                  # 0 = no limit
    [string]$Exclude = '',                  # comma-separated words to drop, e.g. "hummingbird,refurbished"
    # Spec terms, separated by |. A deal is kept if its title contains at least one.
    # End a term with ? to keep it but flag "check variant" (e.g. "RTX 5070?" - it ships as 8GB or 12GB).
    # Spaces and hyphens are ignored when matching, so "RTX 4080" also matches "RTX4080".
    [string]$Require = '',
    # GPU memory floor in GB (e.g. 12). The qualifying cards come from gpu-vram.json, not from the model.
    [int]$MinVram = 0,
    [ValidateSet('auto', 'laptop', 'desktop')][string]$Form = 'auto',   # auto: 'laptop'/'notebook' in the query = laptop
    [string]$Sources = '',                  # comma-separated source names (or the start of them); blank = all enabled
    [string]$OutDir = (Join-Path $PSScriptRoot '..\logs\deals'),
    [string]$FeedFile,                      # testing: read saved RSS files instead of fetching (comma-separated)
    [switch]$Force                          # ignore the 60-minute cache
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $OutDir | Out-Null
$OutDir = (Resolve-Path $OutDir).Path          # tidy "skills\..\logs" into "logs"

# A sentence slips through sometimes ("laptops with at least 12gb of vram"); keep only the product words.
$stop = 'a an the with without at least most of for and or to in on under over below above than more less any some ' +
        'that have has need needs want find check deal deals cheap cheapest best good top me my i please up vram'
$stopSet = @{}; $stop -split ' ' | ForEach-Object { $stopSet[$_] = $true }
$orig  = $Query
$Query = (@(($Query.ToLower() -split '[^a-z0-9.+-]+') | Where-Object { $_ -and -not $stopSet[$_] -and $_ -notmatch '^\d+(gb|tb|mb)$' }) -join ' ').Trim()
if (-not $Query) { throw "No product words left in '$orig'." }
if ($Query -ne $orig.ToLower().Trim()) { Write-Host "Searching for: '$Query'  (from '$orig')" }

$norm = { param($s) ($s.ToLower() -replace '[\s-]+', '') }
if ($MinVram -gt 0) {
    $table = (Get-Content (Join-Path $PSScriptRoot 'gpu-vram.json') -Raw | ConvertFrom-Json).gpus
    if ($Form -eq 'auto') { $Form = if ($Query -match 'laptop|notebook|ultrabook') { 'laptop' } else { 'desktop' } }
    $fromTable = @(foreach ($g in $table) {
        $sizes = @($g.$Form | Where-Object { $_ -ne $null })
        if (-not $sizes) { continue }
        $lo = ($sizes | Measure-Object -Minimum).Minimum; $hi = ($sizes | Measure-Object -Maximum).Maximum
        if ($lo -ge $MinVram) { $g.name } elseif ($hi -ge $MinVram) { "$($g.name)?" }    # ? = only some versions qualify
    })
    Write-Host "GPUs with ${MinVram}GB+ ($Form, from gpu-vram.json): $($fromTable -join ', ')" -ForegroundColor DarkGray
    if (-not $fromTable) { Write-Warning "No $Form GPU in gpu-vram.json has ${MinVram}GB or more." }
    $Require = (@($Require -split '\|' | Where-Object { $_.Trim() }) + $fromTable) -join '|'
}
$reqTerms = @(($Require -split '\|') | ForEach-Object { $_.Trim() } | Where-Object { $_ } | ForEach-Object {
    $check = $_.EndsWith('?')
    [pscustomobject]@{ Label = $_.TrimEnd('?').Trim(); Key = (& $norm $_.TrimEnd('?')); Check = $check } })
$slug  = ($Query.ToLower() -replace '[^a-z0-9]+', '-').Trim('-')
if ($reqTerms.Count) {                       # separate saved files per requirement set
    $r = (& $norm (@($reqTerms | ForEach-Object { $_.Label }) -join '')) -replace '[^a-z0-9]', ''
    $slug += '-' + $r.Substring(0, [math]::Min(24, $r.Length))
}
$seenF = Join-Path $OutDir "seen-$slug.txt"

# ---- fetch every source (cached 60 min per feed, polite pacing) ----------------------
$feeds = @()      # each: @{ Source; Xml }
$notes = @()
if ($FeedFile) {
    foreach ($f in ($FeedFile -split ',')) { $feeds += @{ Source = [IO.Path]::GetFileNameWithoutExtension($f.Trim()); Xml = [xml](Get-Content $f.Trim() -Raw) } }
} else {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $cfg = Get-Content (Join-Path $PSScriptRoot 'deal-sources.json') -Raw | ConvertFrom-Json
    $want = @(($Sources -split ',') | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
    $cacheDir = Join-Path $OutDir 'cache'; New-Item -ItemType Directory -Force $cacheDir | Out-Null
    $sha = [Security.Cryptography.SHA256]::Create()
    $lastHost = ''
    foreach ($s in @($cfg.sources)) {
        if (-not $s.enabled -or -not $s.url) { continue }
        if ($want.Count -and -not @($want | Where-Object { $s.name.ToLower().StartsWith($_) }).Count) { continue }
        $url  = $s.url.Replace('{q}', [uri]::EscapeDataString($Query))
        $key  = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($url))) -replace '-', '').Substring(0, 16)
        $file = Join-Path $cacheDir "$key.xml"
        try {
            if ((Test-Path $file) -and -not $Force -and ((Get-Date) - (Get-Item $file).LastWriteTime).TotalMinutes -lt 60) {
                $content = Get-Content $file -Raw
            } else {
                $h = ([uri]$url).Host
                if ($h -eq $lastHost) { Start-Sleep -Seconds 3 }     # pause between requests to the same site
                $resp = Invoke-WebRequest $url -UseBasicParsing -TimeoutSec 30 -Headers @{ 'User-Agent' = 'fieldkit-deal-watch/0.2 (personal RSS reader)' }
                $content = $resp.Content
                $content | Set-Content $file -Encoding UTF8
                $lastHost = $h
            }
            $feeds += @{ Source = $s.name; Xml = [xml]$content }
        } catch {
            $notes += "$($s.name): couldn't read feed ($($_.Exception.Message))"
        }
    }
}
if ($notes) { $notes | ForEach-Object { Write-Host "  note: $_" -ForegroundColor Yellow } }

# ---- filter -----------------------------------------------------------------------
$drop = @(($Exclude.ToLower() -split ',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$seen = @{}; if (Test-Path $seenF) { Get-Content $seenF | ForEach-Object { $seen[$_] = $true } }

function Get-Text($node) {          # RSS/Atom fields can be plain text, CDATA or elements
    if ($null -eq $node) { '' }
    elseif ($node -is [string]) { $node }
    elseif ($node -is [array]) { Get-Text $node[0] }
    elseif ($node.href) { [string]$node.href }          # Atom <link href="..."/>
    else { [string]$node.InnerText }
}

function Select-Deals([string[]]$must, [int]$minHits = -1) {
    foreach ($feed in $feeds) {
        $items = @($feed.Xml.rss.channel.item) + @($feed.Xml.feed.entry)        # RSS or Atom
        foreach ($it in $items) {
            if (-not $it) { continue }
            $title = Get-Text $it.title
            $desc  = if ($it.description) { Get-Text $it.description } else { Get-Text $it.summary }
            $link  = Get-Text $it.link
            $date  = if ($it.pubDate) { Get-Text $it.pubDate } else { Get-Text $it.updated }
            if (-not $title) { continue }
            $t     = $title.ToLower()
            # Feeds can return off-topic items, so product words must appear in the title.
            # Accept simple plural/singular variants ("feeders" for "feeder").
            $hits = @($must | Where-Object { $t -match ('\b' + [regex]::Escape($_.TrimEnd('s')) + 's?\b') })
            # With required specs, one product word is enough ("Laptop w/ RTX 4080" counts for "gaming laptop").
            $need = if ($minHits -ge 0) { $minHits } elseif ($reqTerms.Count) { [math]::Min(1, $must.Count) } else { $must.Count }
            if ($hits.Count -lt $need) { continue }
            if (@($drop | Where-Object { $t.Contains($_) }).Count) { continue }

            $reqNote = ''
            if ($reqTerms.Count) {
                $nt = & $norm $title
                # Sure terms first, so "RTX 5070 Ti" wins over "RTX 5070?" on a 5070 Ti title.
                $sure = @($reqTerms | Where-Object { -not $_.Check -and $nt.Contains($_.Key) } | Select-Object -First 1)
                if ($sure.Count) { $reqNote = "has $($sure[0].Label)" }
                else {
                    $maybe = @($reqTerms | Where-Object { $_.Check -and $nt.Contains($_.Key) } | Select-Object -First 1)
                    if (-not $maybe.Count) { continue }
                    $reqNote = "CHECK VARIANT: $($maybe[0].Label)"
                    # "RTX 4060 Ti 16GB" - a size written right after the GPU name settles the variant.
                    $nameRx = ($maybe[0].Label -split '\s+' | ForEach-Object { [regex]::Escape($_) }) -join '[\s-]*'
                    if ($MinVram -gt 0 -and $title -match "$nameRx[\s-]*(\d{1,2})\s?GB") {
                        if ([int]$Matches[1] -ge $MinVram) { $reqNote = "has $($maybe[0].Label) $($Matches[1])GB" } else { continue }
                    }
                }
            }

            $price = $null
            if ($title -match '\$\s?(\d{1,5}(?:,\d{3})*(?:\.\d{1,2})?)') { $price = [double]($Matches[1] -replace ',', '') }
            if ($MaxPrice -gt 0 -and $price -and $price -gt $MaxPrice) { continue }

            $text  = ($title + ' ' + ($desc -replace '<[^>]+>', ' ')).ToLower()
            $flags = @()
            if ($reqNote) { $flags += $reqNote }
            if ($text -match 'subscription|cloud service|cloud plan|membership|premium plan|trial') { $flags += 'mentions subscription/trial' }
            if ($text -match 'free (s&h|shipping)|ships free|free delivery') { $flags += 'free shipping' }
            if ($text -match '\bcode\b|coupon|clip') { $flags += 'needs code/coupon' }
            if ($text -match 'expired') { $flags += 'may be expired' }

            [pscustomobject]@{
                New     = $(if ($seen.ContainsKey($link)) { '' } else { 'NEW' })
                Price   = $price
                Source  = $feed.Source
                Title   = $title.Trim()
                Posted  = $(try { ([datetime]$date).ToString('yyyy-MM-dd HH:mm') } catch { [string]$date })
                Flags   = ($flags -join '; ')
                Link    = $link
            }
        }
    }
}

$must  = @(($Query.ToLower() -split '\W+') | Where-Object { $_.Length -gt 2 })
$deals = @(Select-Deals $must | Sort-Object Link -Unique | Sort-Object Posted -Descending)

# Nothing found with several product words? Broaden once: at least half of them, and say so.
if ($deals.Count -eq 0 -and $must.Count -gt 1 -and -not $reqTerms.Count) {
    $half  = [int][math]::Ceiling($must.Count / 2)
    $deals = @(Select-Deals $must $half | Sort-Object Link -Unique | Sort-Object Posted -Descending)
    if ($deals.Count) {
        Write-Host "No deal title had all of '$Query'; showing titles with at least $half of those words." -ForegroundColor Yellow
        $deals | ForEach-Object { $_.Flags = (@('BROADENED') + @($_.Flags -split '; ' | Where-Object { $_ })) -join '; ' }
    }
}

# ---- output -------------------------------------------------------------------------
$srcList = (@($feeds | ForEach-Object { $_.Source }) -join ', ')
$limit   = if ($MaxPrice) { " under `$$MaxPrice" } else { '' }
if ($deals.Count -eq 0) {
    Write-Host "No current matches for '$Query'$limit in: $srcList."
} else {
    Write-Host "`n$($deals.Count) match(es) for '$Query'$limit from: $srcList" -ForegroundColor Cyan
    $deals | Format-Table New, Price, Source, Posted, Title, Flags -AutoSize -Wrap | Out-String -Width 240 | Write-Host
}
$csv = Join-Path $OutDir "deals-$slug.csv"
$deals | Export-Csv $csv -NoTypeInformation -Encoding UTF8

$enc  = { param($s) [System.Net.WebUtility]::HtmlEncode([string]$s) }
$rows = ($deals | ForEach-Object {
    "<tr><td>$(& $enc $_.New)</td><td>$(if ($_.Price) { '$' + $_.Price } )</td><td>$(& $enc $_.Source)</td><td><a href=""$(& $enc $_.Link)"">$(& $enc $_.Title)</a></td><td>$(& $enc $_.Posted)</td><td>$(& $enc $_.Flags)</td></tr>"
}) -join "`n"
$html = @"
<!DOCTYPE html><html><head><meta charset="utf-8"><title>Deals: $(& $enc $Query)</title>
<style>body{font:15px system-ui,sans-serif;margin:24px}td,th{padding:6px 10px;border-bottom:1px solid #ddd;text-align:left}</style></head>
<body><h2>Deals: $(& $enc $Query)</h2><p>Checked $(Get-Date -Format 'yyyy-MM-dd HH:mm') from $(& $enc $srcList). Verify price and shipping on the seller's page before buying.</p>
<table><tr><th></th><th>Price</th><th>Source</th><th>Deal</th><th>Posted</th><th>Notes</th></tr>
$rows
</table></body></html>
"@
$htmlF = Join-Path $OutDir "deals-$slug.html"
$html | Set-Content $htmlF -Encoding UTF8
@($deals | ForEach-Object { $_.Link }) | Add-Content $seenF
Write-Host "Saved: $htmlF"
