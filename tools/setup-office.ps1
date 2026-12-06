<#
  setup-office.ps1 - add document handling to the kit's own Python, then prove it works on this PC. Online once,
  no admin; everything goes into the kit's folder (openadapt\python), nothing into Windows.
    powershell -ExecutionPolicy Bypass -File tools\setup-office.ps1        (or double-click setup-office.bat)
  Libraries (open source, from PyPI, pip checks each download's hash against PyPI's):
    pypdf (BSD) PDF pages, forms, merge/split   pdfplumber + pdfminer.six (MIT) PDF text and tables
    pypdfium2 (Apache/BSD, Google's PDFium) PDF pages to images for OCR   python-docx (MIT) Word
    openpyxl (MIT) Excel   xlrd (BSD) old .xls   python-pptx (MIT) PowerPoint   fpdf2 (LGPL) making PDFs
  The check afterwards loads each one (so a Smart App Control or antivirus block shows up here, not mid-task) and
  round-trips a document through office.py. Log: logs\setup-office.txt
#>
$ErrorActionPreference = 'Stop'
$Kit = Split-Path $PSScriptRoot -Parent
. (Join-Path $Kit 'openadapt\platform.ps1')
$log = Join-Path $Kit 'logs\setup-office.txt'
New-Item -ItemType Directory -Force (Split-Path $log) | Out-Null
Set-Content $log "setup-office $((Get-Date).ToString('yyyy-MM-dd HH:mm'))"
function Say([string]$m, [string]$c = 'Gray') { Write-Host $m -ForegroundColor $c; Add-Content $log $m }
$py = Get-KitPython
if (-not $py) { throw 'The kit''s Python is not set up yet: run openadapt\setup-openadapt.ps1 first.' }
$pkgs = 'pypdf', 'pdfplumber', 'python-docx', 'openpyxl', 'xlrd', 'python-pptx', 'fpdf2'
Say "Installing into $py : $($pkgs -join ', ')" 'Cyan'
& $py -m pip install --upgrade --no-warn-script-location --disable-pip-version-check @pkgs 2>&1 | ForEach-Object { Say "  $_" }
if ($LASTEXITCODE -ne 0) { Say 'pip failed (see above).' 'Red'; exit 1 }

Say 'Checking each library loads on this PC ...' 'Cyan'
$bad = 0
foreach ($m in 'pypdf', 'pdfplumber', 'pypdfium2', 'docx', 'openpyxl', 'xlrd', 'pptx', 'fpdf', 'lxml.etree') {
    $r = & $py -c "import $m, sys; print(getattr(sys.modules['$m'.split('.')[0]], '__version__', 'ok'))" 2>&1
    if ($LASTEXITCODE -eq 0) { Say ("  {0,-11} ok {1}" -f $m, ($r | Select-Object -Last 1)) } else { $bad++; Say ("  {0,-11} FAILED: {1}" -f $m, (($r | Out-String).Trim() -split "`n" | Select-Object -Last 1)) 'Red' }
}
Say 'Round trip: Markdown -> Word -> text, -> PDF -> value, -> Excel, fill a placeholder ...' 'Cyan'
$t = Join-Path ([IO.Path]::GetTempPath()) "occ-office-test-$PID"; New-Item -ItemType Directory -Force $t | Out-Null
try {
    Set-Content (Join-Path $t 'n.md') "# Test`nInvoice No: INV-42`nDear {{name}},`n`n| A | B |`n|---|---|`n| 1 | 2 |" -Encoding UTF8
    $o = Join-Path $PSScriptRoot 'office.py'
    $checks = @(
        @{ n = 'make Word';  a = @('new', "$t\n.docx", '--from', "$t\n.md");  want = 'n.docx' }
        @{ n = 'read Word';  a = @('value', "$t\n.docx", 'Invoice No');       want = 'INV-42' }
        @{ n = 'fill Word';  a = @('fill', "$t\n.docx", '--set', 'name=Pat'); want = 'filled' }
        @{ n = 'make PDF';   a = @('new', "$t\n.pdf", '--from', "$t\n.md");   want = 'n.pdf' }
        @{ n = 'read PDF';   a = @('value', "$t\n.pdf", 'Invoice No');        want = 'INV-42' }
        @{ n = 'PDF table';  a = @('tables', "$t\n.pdf");                     want = 'A\s+B' }
        @{ n = 'PDF image';  a = @('images', "$t\n.pdf", '--out', "$t\img");  want = 'page001' }
        @{ n = 'make Excel'; a = @('new', "$t\n.xlsx", '--from', "$t\n.md");  want = 'n.xlsx' }
    )
    foreach ($c in $checks) {
        $r = (& $py -X utf8 $o @($c.a) 2>&1 | Out-String)
        if ($r -match $c.want) { Say "  $($c.n): ok" } else { $bad++; Say "  $($c.n): FAILED $($r.Trim())" 'Red' }
    }
    if ((Get-Item "$t\img\page001.png" -ErrorAction SilentlyContinue)) {
        $ocr = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'ocr-image.ps1') "$t\img\page001.png" 2>&1 | Out-String
        if ($ocr -match 'INV-?42|Invoice') { Say '  OCR of a rendered page: ok' } else { Say "  OCR of a rendered page: no text read ($($ocr.Trim()))" 'Yellow' }
    }
} finally { Remove-Item $t -Recurse -Force -ErrorAction SilentlyContinue }
if ($bad) { Say "$bad check(s) failed." 'Red'; exit 1 }
Say 'Document handling is ready: tools\office.ps1 help' 'Green'
