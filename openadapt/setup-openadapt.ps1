<#
  setup-openadapt.ps1 - the kit's own Python, in this folder (run once, online). No admin, no install, any drive letter.

    python\     Python 3.12 embeddable + pip + Apprise (notices to Telegram, email, Discord ...) + document libraries

  What uses it: the agent (agent\occ_agent.py, standard library only), notices, and the add-ons that bring their own
  packages (part design, page watching, the game demo). Seeing and using the screen needs nothing from here: that is
  hands.ps1, which uses what Windows already has.

    powershell -ExecutionPolicy Bypass -File setup-openadapt.ps1          (-Force rebuilds it)
#>
param(
    [string]$PythonVersion = '3.12.10',   # last 3.12 release with a Windows embeddable zip
    [switch]$Force,
    [switch]$NoBrowser, [switch]$Desktop  # accepted for older callers; nothing to do any more
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'          # makes Invoke-WebRequest much faster in PS 5.1
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Root   = $PSScriptRoot
$PyDir  = Join-Path $Root 'python'
$Py     = Join-Path $PyDir 'python.exe'
$Tmp    = Join-Path $Root '_setup'
New-Item -ItemType Directory -Force $Tmp, (Join-Path $Root 'logs') | Out-Null

function Step($msg) { Write-Host "`n== $msg" -ForegroundColor Cyan }

# 1. Embeddable Python -----------------------------------------------------------
if ((Test-Path $Py) -and -not $Force) {
    Step "Python already present ($PyDir) - use -Force to rebuild"
} else {
    if (Test-Path $PyDir) { Remove-Item $PyDir -Recurse -Force }
    $zip = Join-Path $Tmp "python-$PythonVersion-embed-amd64.zip"
    Step "Downloading Python $PythonVersion embeddable (about 11 MB)"
    Invoke-WebRequest "https://www.python.org/ftp/python/$PythonVersion/python-$PythonVersion-embed-amd64.zip" -OutFile $zip -UseBasicParsing
    Expand-Archive $zip -DestinationPath $PyDir -Force

    # The ._pth file controls sys.path. Relative entries are relative to python.exe, which is what makes the folder
    # drive-letter independent. 'import site' enables site-packages.
    $pth = Get-ChildItem $PyDir -Filter 'python3*._pth' | Select-Object -First 1
    if (-not $pth) { throw "No ._pth file found in $PyDir" }
    $stdlibZip = ($pth.BaseName) + '.zip'                    # e.g. python312.zip
    Set-Content -Path $pth.FullName -Encoding ASCII -Value @($stdlibZip, '.', 'Lib\site-packages', 'import site')

    Step 'Installing pip'
    $getPip = Join-Path $Tmp 'get-pip.py'
    Invoke-WebRequest 'https://bootstrap.pypa.io/get-pip.py' -OutFile $getPip -UseBasicParsing
    & $Py $getPip --no-warn-script-location
    if ($LASTEXITCODE -ne 0) { throw 'get-pip failed' }
}

# 2. Apprise (optional: Telegram notices work without it) ---------------------------
Step 'Installing Apprise (notices to Telegram, email, Discord ...)'
& $Py -m pip install --upgrade --no-warn-script-location apprise
if ($LASTEXITCODE -ne 0) { Write-Warning 'Apprise did not install; Telegram notices still work without it.' }

# 2b. Documents: PDF, Word, Excel, PowerPoint (tools\office.ps1). Same list as tools\setup-office.ps1 ----------------
Step 'Installing document handling (pypdf, pdfplumber, python-docx, openpyxl, xlrd, python-pptx, fpdf2)'
& $Py -m pip install --upgrade --no-warn-script-location --disable-pip-version-check pypdf pdfplumber python-docx openpyxl xlrd python-pptx fpdf2
if ($LASTEXITCODE -ne 0) { Write-Warning 'Document handling did not install; run tools\setup-office.ps1 later.' }

# 3. Smoke test --------------------------------------------------------------------
Step 'Checking Python and the agent start'
& $Py -X utf8 (Join-Path $Root 'agent\occ_agent.py') --help | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'The agent did not start with this Python' }

Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue
$size = '{0:N0} MB' -f ((Get-ChildItem $PyDir -Recurse -File | Measure-Object Length -Sum).Sum / 1MB)
Step "Done. Python folder: $size"
Write-Host 'Next:  Open-Cruise-Control.bat     (the window: type a request, or record a task)'
