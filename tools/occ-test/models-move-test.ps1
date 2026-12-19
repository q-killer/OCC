<#
  models-move-test.ps1 - checks that the installer brings models over from the folder it runs from, not downloading them.
  platform.ps1 Move-KitModels, on made-up models in a temp folder. Changes nothing else.
    powershell -ExecutionPolicy Bypass -File tools\occ-test\models-move-test.ps1        (also run by umbrella-test.ps1)
  Exit code = failures.
#>
$ErrorActionPreference = 'Stop'
$Kit = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
. (Join-Path $Kit 'openadapt\platform.ps1')
$tmp = Join-Path $env:TEMP "occ-models-test-$PID"; New-Item -ItemType Directory -Force $tmp | Out-Null
$fails = 0
function Check([string]$what, [bool]$ok, [string]$detail = '') {
    if (-not $ok) { $script:fails++ }
    Write-Host ("  {0}  {1}{2}" -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $what, $(if (-not $ok -and $detail) { "  - $detail" } else { '' }))
}
# A made-up Ollama models folder: two blobs and the manifest that names them, as Ollama lays them out.
function New-Models([string]$root, [string]$tag) {
    $b = Join-Path $root 'blobs'; $m = Join-Path $root "manifests\registry.ollama.ai\library\test-model"
    New-Item -ItemType Directory -Force $b, $m | Out-Null
    Set-Content (Join-Path $b "sha256-aaa$tag") -Value ('weights ' + $tag) -Encoding ASCII
    Set-Content (Join-Path $b "sha256-bbb$tag") -Value ('config ' + $tag) -Encoding ASCII
    Set-Content (Join-Path $m $tag) -Value ('{"layers":["aaa' + $tag + '","bbb' + $tag + '"]}') -Encoding ASCII
}
try {
    Write-Host '== same drive: moved'
    $src = Join-Path $tmp 'Desktop\OCC\models\ollama'; $dst = Join-Path $tmp 'AppData\OCC\models\ollama'
    New-Models $src '1b'
    $r = Move-KitModels $src $dst
    Check 'three files moved' ($r.How -eq 'moved' -and $r.Files -eq 3) "$($r.How) $($r.Files) $($r.Skipped)"
    Check 'the manifest and both blobs are in the new folder' ((Test-Path (Join-Path $dst 'blobs\sha256-aaa1b')) -and (Test-Path (Join-Path $dst 'blobs\sha256-bbb1b')) -and (Test-Path (Join-Path $dst 'manifests\registry.ollama.ai\library\test-model\1b')))
    Check 'and gone from the old one (moved, not copied)' (-not (Test-Path (Join-Path $src 'blobs\sha256-aaa1b')))
    $r = Move-KitModels $src $dst
    Check 'running it again finds nothing more to bring' ($r.How -eq '' -and $r.Files -eq 0)

    Write-Host '== a file already in the new folder is kept'
    New-Models $src '1b'
    Set-Content (Join-Path $dst 'blobs\sha256-aaa1b') -Value 'already here' -Encoding ASCII
    Remove-Item (Join-Path $dst 'blobs\sha256-bbb1b')
    $r = Move-KitModels $src $dst
    Check 'only the missing blob is brought' ($r.Files -eq 1) "$($r.Files)"
    Check 'the one already there is not overwritten' ((Get-Content (Join-Path $dst 'blobs\sha256-aaa1b')) -eq 'already here')

    Write-Host '== another drive (a USB stick): copied, the stick keeps its own'
    $stick = Join-Path $tmp 'Stick\OCC\models\ollama'; New-Models $stick '4b'
    $r = Move-KitModels $stick $dst -Copy
    Check 'copied' ($r.How -eq 'copied' -and $r.Files -eq 3) "$($r.How) $($r.Files) $($r.Skipped)"
    Check 'the stick still has them' (Test-Path (Join-Path $stick 'blobs\sha256-aaa4b'))
    Check 'and so does the new folder' (Test-Path (Join-Path $dst 'manifests\registry.ollama.ai\library\test-model\4b'))

    Write-Host '== nothing to bring'
    $r = Move-KitModels (Join-Path $tmp 'nowhere') $dst
    Check 'a folder with no models: nothing done' ($r.How -eq '' -and $r.Files -eq 0)
    $r = Move-KitModels $dst $dst
    Check 'the same folder: nothing done' ($r.How -eq '' -and $r.Files -eq 0)
    New-Item -ItemType Directory -Force (Join-Path $tmp 'x\manifests') | Out-Null
    Set-Content (Join-Path $tmp 'x\notes.txt') 'not a model' -Encoding ASCII
    $r = Move-KitModels (Join-Path $tmp 'x') $dst
    Check 'files outside blobs and manifests are left alone' ($r.Files -eq 0 -and (Test-Path (Join-Path $tmp 'x\notes.txt')))

    Write-Host '== the installer calls it'
    $ins = Get-Content (Join-Path $Kit 'install-occ.ps1') -Raw
    Check 'install-occ.ps1 brings models over from the folder it runs from' ($ins -match "Move-KitModels \(Join-Path \`$src 'models/ollama'\) \(Join-Path \`$Dir 'models/ollama'\)")
} finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host $(if ($fails) { "$fails FAILED" } else { 'ALL PASSED' })
exit $fails
