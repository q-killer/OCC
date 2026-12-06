<#
  copy-models.ps1 - copy chosen Ollama models from your full library to the USB.
  Copies each model's manifest plus only the blobs it needs; skips blobs already there.
  Example:
    .\copy-models.ps1 qwen3.5:9b,gpt-oss:20b
    .\copy-models.ps1 gemma4:12b -From Q:\OllamaModels -To F:\fieldkit\models\ollama
#>
param(
  [Parameter(Mandatory, Position = 0)][string[]]$Models,
  [string]$From = 'Q:\OllamaModels',
  [string]$To   = 'F:\fieldkit\models\ollama'
)
$ErrorActionPreference = 'Stop'

function Get-ManifestRel([string]$m) {
  $name, $tag = $m -split ':', 2
  if (-not $tag) { $tag = 'latest' }
  if ($name -notmatch '/') { $name = "library/$name" }
  "manifests\registry.ollama.ai\$($name -replace '/','\')\$tag"
}

# Plan first: find manifests, add up what still needs copying, check free space.
$plan = foreach ($m in $Models) {
  $rel = Get-ManifestRel $m
  $man = Join-Path $From $rel
  if (-not (Test-Path $man)) { Write-Warning "$m not found under $From (run 'ollama list' to check the name)"; continue }
  $j = Get-Content $man -Raw | ConvertFrom-Json
  $blobs = @($j.config) + @($j.layers) | ForEach-Object {
    $file = $_.digest -replace ':', '-'
    [pscustomobject]@{ File = $file; Size = [int64]$_.size; Needed = -not (Test-Path (Join-Path $To "blobs\$file")) }
  }
  [pscustomobject]@{ Model = $m; Rel = $rel; Blobs = $blobs }
}
if (-not $plan) { Write-Host 'Nothing to copy.'; exit 1 }

$needGB = [math]::Round((($plan.Blobs | Where-Object Needed | Measure-Object Size -Sum).Sum) / 1GB, 1)
$drive  = (Split-Path $To -Qualifier).TrimEnd(':')
$vol    = Get-Volume -DriveLetter $drive
$freeGB = [math]::Round($vol.SizeRemaining / 1GB, 1)
Write-Host "To copy: $needGB GB   Free on ${drive}: $freeGB GB   ($($vol.FileSystem))"
if ($vol.FileSystem -eq 'FAT32') { throw "$drive`: is FAT32 - model files over 4GB won't fit. Use exFAT or NTFS." }
if ($needGB -gt $freeGB - 1) { throw "Not enough space on $drive`:." }

foreach ($p in $plan) {
  foreach ($b in $p.Blobs | Where-Object Needed) {
    $dst = Join-Path $To "blobs\$($b.File)"
    New-Item -ItemType Directory (Split-Path $dst) -Force | Out-Null
    Write-Host ("  {0}  {1:N1} GB" -f $p.Model, ($b.Size / 1GB))
    Copy-Item (Join-Path $From "blobs\$($b.File)") "$dst.part" -Force
    Move-Item "$dst.part" $dst -Force          # only appears complete once fully copied
  }
  $manDst = Join-Path $To $p.Rel
  New-Item -ItemType Directory (Split-Path $manDst) -Force | Out-Null
  Copy-Item (Join-Path $From $p.Rel) $manDst -Force
  Write-Host "copied $($p.Model)"
}
