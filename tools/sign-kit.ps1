<#
  sign-kit.ps1 - sign the kit's scripts and the unsigned programs it carries (Goose) with YOUR Microsoft Artifact Signing
  account, so Windows treats them as coming from a verified publisher. Run on your own PC, not on client machines.

  Once, on your PC:
    1. Artifact Signing account + certificate profile in Azure (Public Trust), identity validated.
    2. Windows SDK's signtool.exe, and the Artifact Signing client ("dlib"), per Microsoft's Artifact Signing quickstart.
    3. Sign in so the client can get a token:  az login   (or set the AZURE_CLIENT_ID / _SECRET / _TENANT_ID variables)
    4. Copy tools\sign-kit.example.json to tools\sign-kit.json and fill in your endpoint, account and profile names.
  Then:
    powershell -ExecutionPolicy Bypass -File tools\sign-kit.ps1 -WhatIf      list what would be signed
    powershell -ExecutionPolicy Bypass -File tools\sign-kit.ps1              sign, then re-check with audit-signatures.ps1

  Only files that are unsigned get signed; files already signed by their own publisher (Ollama, Python, Node, ...)
  are left alone. Programs are signed only if their checksum was verified at download (a .verified file or
  setup-goose.ps1's check), so you never put your name on a file nobody checked.
  After signing, a script you edit loses its signature (that's the point) - sign again after changes.
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$Config = (Join-Path $PSScriptRoot 'sign-kit.json'), [string]$SignTool, [string]$Dlib)
$ErrorActionPreference = 'Stop'
$Kit = Split-Path $PSScriptRoot -Parent
if (-not (($PSVersionTable.PSEdition -eq 'Desktop') -or $IsWindows)) { throw 'Authenticode signing runs on Windows. (Mac programs: sign with your Apple Developer ID on a Mac.)' }
if (-not (Test-Path $Config)) { throw "Missing $Config. Copy sign-kit.example.json to sign-kit.json and fill it in." }
$cfg = Get-Content $Config -Raw | ConvertFrom-Json
if (-not $SignTool) { $SignTool = $cfg.signtool }
if (-not $SignTool) { $SignTool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe" -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName }
if (-not $Dlib) { $Dlib = $cfg.dlib }
foreach ($x in @(@('signtool.exe', $SignTool), @('Artifact Signing dlib', $Dlib))) { if (-not $x[1] -or -not (Test-Path $x[1])) { throw "$($x[0]) not found ($($x[1])). Set it in sign-kit.json." } }

# metadata the dlib reads: endpoint, account, certificate profile
$meta = Join-Path $env:TEMP 'fk-sign-metadata.json'
[ordered]@{ Endpoint = $cfg.endpoint; CodeSigningAccountName = $cfg.account; CertificateProfileName = $cfg.profile } | ConvertTo-Json | Set-Content $meta -Encoding ASCII

# what to sign: unsigned kit scripts + unsigned programs that were checksum-verified when downloaded
$scripts = @('openadapt', 'tools') | ForEach-Object { Get-ChildItem (Join-Path $Kit $_) -Recurse -File -ErrorAction SilentlyContinue } |
            Where-Object { $_.Extension -in '.ps1', '.psm1' } |
           Where-Object { $_.FullName.Substring($Kit.Length) -notmatch "[\\/](python|browsers|node_modules|cache|work|home)[\\/]" }
$scripts += Get-ChildItem $Kit -File -Filter *.ps1
$progs = @()
$gooseCur = Join-Path $Kit 'tools\goose\current.txt'
if (Test-Path $gooseCur) { $progs += Get-Item (Join-Path (Join-Path $Kit 'tools\goose') ((Get-Content $gooseCur -Raw).Trim())) }   # verified by setup-goose.ps1
$progs += Get-ChildItem (Join-Path $Kit 'bin') -Recurse -File -Filter .verified -ErrorAction SilentlyContinue | ForEach-Object {
    Get-ChildItem $_.DirectoryName -Recurse -File -Include *.exe, *.dll }                                                    # verified by setup-platform.ps1
$todo = @($scripts + $progs | Sort-Object FullName -Unique | Where-Object { (Get-AuthenticodeSignature $_.FullName).Status -eq 'NotSigned' })
if (-not $todo) { Write-Host 'Nothing unsigned to sign.'; return }
Write-Host "$($todo.Count) unsigned file(s):"; $todo | ForEach-Object { Write-Host "  $($_.FullName.Substring($Kit.Length + 1))" }
if (-not $PSCmdlet.ShouldProcess("$($todo.Count) files", 'Sign with Artifact Signing')) { return }

# signtool takes many files per call; batches keep the command line short
$ts = if ($cfg.timestamp) { $cfg.timestamp } else { 'http://timestamp.acs.microsoft.com' }
for ($i = 0; $i -lt $todo.Count; $i += 25) {
    $batch = $todo[$i..([math]::Min($i + 24, $todo.Count - 1))] | ForEach-Object { $_.FullName }
    & $SignTool sign /v /fd SHA256 /tr $ts /td SHA256 /dlib $Dlib /dmdf $meta @batch
    if ($LASTEXITCODE -ne 0) { throw "signtool failed (exit $LASTEXITCODE) on batch starting at $($batch[0])." }
}
Remove-Item $meta -ErrorAction SilentlyContinue
& (Join-Path $PSScriptRoot 'audit-signatures.ps1') -UnsignedOnly
