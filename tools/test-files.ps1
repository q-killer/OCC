<#
  test-files.ps1 - check the kit's file tools on this PC: download (checksum, resume, unpack), copy to a folder or share
  (verified, conflicts, backups) and documents (office.ps1). Everything happens in a temp folder, removed afterwards.
  Needs the internet for the download part (a 100 KB file from PyPI whose SHA-256 never changes). No admin.
    powershell -ExecutionPolicy Bypass -File tools\test-files.ps1            Exit code = number of failed checks.
#>
$ErrorActionPreference = 'Continue'
$fails = 0
function Check([string]$name, [scriptblock]$test) {
    try { $r = & $test; if ($r) { Write-Host "  PASS  $name" -ForegroundColor Green } else { $script:fails++; Write-Host "  FAIL  $name" -ForegroundColor Red } }
    catch { $script:fails++; Write-Host "  FAIL  $name : $($_.Exception.Message)" -ForegroundColor Red }
}
$ps = if ($PSVersionTable.PSEdition -eq 'Desktop') { Join-Path $PSHOME 'powershell.exe' } else { (Get-Process -Id $PID).Path }
function Run([string]$script) { & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $script) @args 2>&1 | Out-String }
$t = Join-Path ([IO.Path]::GetTempPath()) "occ-files-$PID"; New-Item -ItemType Directory -Force $t | Out-Null
$url = 'https://files.pythonhosted.org/packages/07/5a/377161c2d3538d1990d7af382c79f3b2372e880b65de21b01b1a2b78691e/xlrd-2.0.2.tar.gz'
$sha = '08b5e25de58f21ce71dc7db3b3b8106c1fa776f3024c54e45b45b374e89234c9'
try {
    Write-Host 'Downloads (fetch.ps1)' -ForegroundColor Cyan
    Check 'download, checksum matches, unpack' { (Run fetch.ps1 $url -Out "$t/dl" -Sha256 $sha -Extract) -match 'sha256 matches' -and (Test-Path "$t/dl/xlrd-2.0.2/xlrd-2.0.2/setup.py") }
    Check 'refuses to download over an existing file' { (Run fetch.ps1 $url -Out "$t/dl") -match 'already exists' }
    Check 'wrong checksum: refused and the file removed' { ((Run fetch.ps1 $url -Out "$t/bad" -Sha256 ('0' * 64)) -match 'CHECKSUM MISMATCH') -and -not (Test-Path "$t/bad/xlrd-2.0.2.tar.gz") }
    if ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows) {
        Check 'marked as downloaded from the internet' { (Get-Content "$t/dl/xlrd-2.0.2.tar.gz" -Stream Zone.Identifier -ErrorAction Stop) -match 'ZoneId=3' }
    }

    Write-Host 'Copies (put.ps1)' -ForegroundColor Cyan
    New-Item -ItemType Directory -Force "$t/src/sub", "$t/share" | Out-Null
    Set-Content "$t/src/a.txt" 'one'; Set-Content "$t/src/sub/b.txt" 'two'
    Check 'copy a folder, every file verified' { (Run put.ps1 "$t/src" "$t/share") -match 'SHA-256 matches' -and (Test-Path "$t/share/src/sub/b.txt") }
    Check 'second run copies nothing' { (Run put.ps1 "$t/src" "$t/share") -match 'Nothing to copy' }
    Start-Sleep 1; Set-Content "$t/src/a.txt" 'one, changed'
    Check 'changed file: nothing overwritten, conflict listed' { ((Run put.ps1 "$t/src" "$t/share") -match 'Nothing copied') -and ((Get-Content "$t/share/src/a.txt") -eq 'one') }
    Check '-IfExists newer -Backup replaces it and keeps the old one' {
        ((Run put.ps1 "$t/src" "$t/share" -IfExists newer -Backup) -match 'SHA-256 matches') -and ((Get-Content "$t/share/src/a.txt") -eq 'one, changed') -and @(Get-ChildItem "$t/share/src" -Filter 'a (replaced*').Count -eq 1 }
    if ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows) {
        Check 'unreachable share: a clear message' { (Run put.ps1 "$t\src\a.txt" '\\occ-no-such-server\share\x') -match "Can't reach the share" }
    }

    Write-Host 'Documents (office.ps1)' -ForegroundColor Cyan
    Set-Content "$t/n.md" "# Visit`nInvoice No: INV-77`nDear {{name}},`n`n| Part | Qty |`n|---|---|`n| SFP | 2 |" -Encoding UTF8
    Check 'Markdown to Word, value read back' { (Run office.ps1 new "$t/n.docx" --from "$t/n.md") -match 'n.docx' -and (Run office.ps1 value "$t/n.docx" 'Invoice No') -match 'INV-77' }
    Check 'fill a placeholder (new file, original untouched)' { (Run office.ps1 fill "$t/n.docx" --set name=Pat) -match 'filled' -and (Run office.ps1 text "$t/n (filled).docx") -match 'Dear Pat' -and (Run office.ps1 text "$t/n.docx") -match '\{\{name\}\}' }
    Check 'PDF made, its table read back' { (Run office.ps1 new "$t/n.pdf" --from "$t/n.md") -match 'n.pdf' -and (Run office.ps1 tables "$t/n.pdf") -match 'SFP\s+2' }
    Check 'compare two documents' { (Run office.ps1 compare "$t/n.docx" "$t/n (filled).docx") -match 'Dear Pat' }
} finally { Remove-Item $t -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host $(if ($fails) { "$fails check(s) failed." } else { 'All file-tool checks passed.' }) -ForegroundColor $(if ($fails) { 'Red' } else { 'Green' })
exit $fails
