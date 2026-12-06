<#
  put.ps1 - copy files or a folder to a shared drive (\\server\share\...), a mapped drive, a OneDrive/SharePoint
  synced folder or any local folder, and prove every file arrived intact. No admin; it uses the person's own access.
    & "$env:OCC_KIT\tools\put.ps1" C:\Reports\visit.pdf \\fileserver\jobs\2026\ACME
    & "$env:OCC_KIT\tools\put.ps1" C:\Reports\Visit-12 \\fileserver\jobs\2026\ACME          (the folder Visit-12 goes inside)
    ... -IfExists never|newer|always     never (default): if any destination file exists and differs, nothing is copied
                                         and the conflicts are listed. newer: replace only older copies. always: replace.
    ... -Backup                          with newer/always: keep each replaced file as "<name> (replaced <time>).<ext>"
    ... -Credential                      the share needs another account: Windows asks the person for it (never stored)
  How: robocopy (built into Windows; restartable, retries flaky shares 3x), else Copy-Item. Afterwards every copied file's
  SHA-256 is compared with the original. It never deletes anything. Log of what went where: logs\put.txt
#>
param(
    [Parameter(Mandatory, Position = 0)][string]$Source,
    [Parameter(Mandatory, Position = 1)][string]$Destination,
    [ValidateSet('never', 'newer', 'always')][string]$IfExists = 'never',
    [switch]$Backup,
    [switch]$Credential
)
$ErrorActionPreference = 'Stop'
$Kit = Split-Path $PSScriptRoot -Parent
$LogFile = Join-Path $Kit 'logs\put.txt'; New-Item -ItemType Directory -Force (Split-Path $LogFile) | Out-Null
function Say([string]$m, [string]$c = 'Gray') { Write-Host $m -ForegroundColor $c; Add-Content $LogFile "$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))  $m" }

$src = (Resolve-Path -LiteralPath $Source).Path
$isDir = Test-Path -LiteralPath $src -PathType Container

# ---- reach the destination -------------------------------------------------------------------------------------
if ($Credential -and $Destination -match '^\\\\[^\\]+\\[^\\]+') {
    $root = $Matches[0]
    $cred = Get-Credential -Message "Account for $root"
    New-PSDrive -Name ("OCC" + (Get-Random -Maximum 9999)) -PSProvider FileSystem -Root $root -Credential $cred -Scope Script | Out-Null
}
if (-not (Test-Path -LiteralPath $Destination)) {
    $parent = Split-Path $Destination
    if ($Destination -match '^\\\\' -and -not (Test-Path -LiteralPath ($Destination -replace '^(\\\\[^\\]+\\[^\\]+).*', '$1'))) {
        throw "Can't reach the share $($Destination -replace '^(\\\\[^\\]+\\[^\\]+).*', '$1'): not on that network (VPN?), no access, or it needs another account (-Credential)."
    }
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        throw "$parent doesn't exist. Only the last folder of the destination is created, so a typo can't make a new folder tree on a share: check the path, or create $parent first."
    }
    New-Item -ItemType Directory -Force $Destination | Out-Null
    Say "created folder $Destination"
}
$destRoot = if ($isDir) { Join-Path $Destination (Split-Path $src -Leaf) } else { $Destination }

# ---- what would happen to each file ----------------------------------------------------------------------------
$files = if ($isDir) { @(Get-ChildItem -LiteralPath $src -Recurse -File -Force) } else { @(Get-Item -LiteralPath $src) }
$plan = foreach ($f in $files) {
    $rel = if ($isDir) { $f.FullName.Substring($src.TrimEnd('\', '/').Length + 1) } else { $f.Name }
    $dst = Join-Path $destRoot $rel
    $state = 'new'
    if (Test-Path -LiteralPath $dst) {
        $d = Get-Item -LiteralPath $dst
        if ($d.Length -eq $f.Length -and (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash -eq (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash) { $state = 'same' }
        elseif ($d.LastWriteTimeUtc -ge $f.LastWriteTimeUtc) { $state = 'destination newer' }
        else { $state = 'destination older' }
    }
    [pscustomobject]@{ src = $f.FullName; dst = $dst; rel = $rel; state = $state; bytes = $f.Length }
}
$conflicts = @($plan | Where-Object { $_.state -like 'destination*' })
if ($conflicts -and $IfExists -eq 'never') {
    Say "Nothing copied: $($conflicts.Count) file(s) already exist at the destination with different content:" 'Yellow'
    $conflicts | Select-Object -First 25 | ForEach-Object { Say "  $($_.state): $($_.dst)" 'Yellow' }
    Say 'Run again with -IfExists newer (replace only older copies) or -IfExists always, adding -Backup to keep the replaced ones.' 'Yellow'
    exit 1
}
$todo = @($plan | Where-Object { $_.state -eq 'new' -or ($_.state -eq 'destination older' -and $IfExists -in 'newer', 'always') -or ($_.state -eq 'destination newer' -and $IfExists -eq 'always') })
if (-not $todo) { Say "Nothing to copy: the destination already has identical copies of all $($plan.Count) file(s)." 'Green'; @{ copied = 0; same = $plan.Count; destination = $destRoot } | ConvertTo-Json; return }

if ($Backup) {
    $stamp = (Get-Date).ToString('yyyy-MM-dd HHmm')
    foreach ($t in $todo | Where-Object { $_.state -ne 'new' }) {
        $b = Join-Path (Split-Path $t.dst) ("{0} (replaced {1}){2}" -f [IO.Path]::GetFileNameWithoutExtension($t.dst), $stamp, [IO.Path]::GetExtension($t.dst))
        Copy-Item -LiteralPath $t.dst -Destination $b; Say "  kept the old copy as $b"
    }
}

# ---- copy ------------------------------------------------------------------------------------------------------
$robo = Get-Command robocopy.exe -ErrorAction SilentlyContinue
$skipped = @($plan | Where-Object { $_ -notin $todo })
if ($robo) {
    # robocopy copies only what is listed; /XX keeps it from touching anything else at the destination.
    $groups = $todo | Group-Object { Split-Path $_.src }
    foreach ($g in $groups) {
        $rel = Split-Path $g.Group[0].rel
        $to = if ($rel) { Join-Path $destRoot $rel } else { $destRoot }
        $names = @($g.Group | ForEach-Object { Split-Path $_.src -Leaf })
        & $robo.Source $g.Name $to $names /Z /R:3 /W:5 /COPY:DAT /IS /IT /XX /NP /NJH /NJS /NDL | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "robocopy failed copying to $to (exit $LASTEXITCODE)." }
    }
    $how = 'robocopy'
} else {
    foreach ($t in $todo) { New-Item -ItemType Directory -Force (Split-Path $t.dst) | Out-Null; Copy-Item -LiteralPath $t.src -Destination $t.dst -Force }
    $how = 'Copy-Item'
}

# ---- prove it --------------------------------------------------------------------------------------------------
$bad = @()
foreach ($t in $todo) {
    if (-not (Test-Path -LiteralPath $t.dst) -or (Get-FileHash -LiteralPath $t.dst -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $t.src -Algorithm SHA256).Hash) { $bad += $t.dst }
}
$sum = [double]($todo | Measure-Object bytes -Sum).Sum
$mb = [math]::Round($sum / 1MB, 2)
$size = if ($sum -ge 1MB) { "$mb MB" } elseif ($sum -ge 1KB) { "$([math]::Round($sum / 1KB)) KB" } else { "$sum bytes" }
if ($bad) { Say "COPY NOT VERIFIED for $($bad.Count) file(s):" 'Red'; $bad | ForEach-Object { Say "  $_" 'Red' }; exit 2 }
Say "Copied $($todo.Count) file(s), $size, to $destRoot with $how; every copy's SHA-256 matches the original.$(if ($skipped) { " $($skipped.Count) already identical or left as they were." })" 'Green'
[ordered]@{ copied = $todo.Count; mb = $mb; verified = $true; destination = $destRoot; skipped = $skipped.Count } | ConvertTo-Json
