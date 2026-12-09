<#
  tidy-windows.ps1 - fewer File Explorer windows: duplicates (the same folder open twice) are closed, and at most
  -Max (default 5) stay open, the ones you looked at last. Closing an Explorer window loses nothing (no unsaved work).
    tidy-windows.ps1                 do it
    tidy-windows.ps1 -Max 3          keep at most 3
    tidy-windows.ps1 -WhatIf         only list what it would close
  Also double-click tools\tidy-windows.bat. Uses Windows' own Shell.Application; no admin, nothing installed, nothing
  else is touched (other programs' windows, consoles, the taskbar and desktop stay as they are).
#>
param([int]$Max = 5, [switch]$WhatIf)
$ErrorActionPreference = 'Stop'
if ($Max -lt 1) { $Max = 1 }
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$AE = [System.Windows.Automation.AutomationElement]

# Front-to-back order of the top-level windows (UI Automation lists them that way): rank 0 = the one in front.
$rank = @{}; $i = 0
foreach ($w in $AE::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition)) {
    try { $rank[[int64]$w.Current.NativeWindowHandle] = $i++ } catch { }
}

$shell = New-Object -ComObject Shell.Application
$wins = @(foreach ($w in @($shell.Windows())) {
    try {
        if ([string]$w.FullName -notmatch '\\explorer\.exe$') { continue }        # Internet Explorer leftovers etc.
        $path = try { [string]$w.Document.Folder.Self.Path } catch { [string]$w.LocationURL }
        $h = [int64]$w.HWND
        [pscustomobject]@{ Win = $w; Path = $path; Title = [string]$w.LocationName; Rank = $(if ($rank.ContainsKey($h)) { $rank[$h] } else { 9999 }) }
    } catch { }
}) | Sort-Object Rank

$keep = New-Object System.Collections.Generic.List[object]; $close = New-Object System.Collections.Generic.List[object]
$seen = @{}
foreach ($w in $wins) {
    $k = $w.Path.ToLower().TrimEnd('\')
    if ($seen.ContainsKey($k)) { $close.Add([pscustomobject]@{ W = $w; Why = 'same folder open in front of it' }); continue }
    $seen[$k] = $true
    if ($keep.Count -ge $Max) { $close.Add([pscustomobject]@{ W = $w; Why = "more than $Max open (this one was furthest back)" }); continue }
    $keep.Add($w)
}
Write-Host "File Explorer windows: $($wins.Count) open, keeping $($keep.Count), closing $($close.Count)."
foreach ($c in $close) {
    Write-Host "  $(if ($WhatIf) { 'would close' } else { 'closing' }): $($c.W.Title)  [$($c.W.Path)]  - $($c.Why)"
    if (-not $WhatIf) { try { $c.W.Win.Quit() } catch { Write-Host "    couldn't close it: $($_.Exception.Message)" } }
}
foreach ($k in $keep) { Write-Host "  kept: $($k.Title)  [$($k.Path)]" }
