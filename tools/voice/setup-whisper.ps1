<#
  setup-whisper.ps1 - better listening for OCC: whisper.cpp (speech to text, offline, on this PC) and one English model.
    powershell -ExecutionPolicy Bypass -File tools\voice\setup-whisper.ps1 [-Model tiny|base|small]
  What it adds, into tools\voice\whisper\ (no admin, nothing in Windows itself):
    whisper.cpp's own Windows build (whisper-bin-x64.zip, about 4 MB), from its GitHub releases. Only installed when
    GitHub publishes a SHA-256 for that file and the download matches it.
    An English model from Hugging Face, checked against the hash pinned below:
      tiny  75 MB  fastest, rougher     base  148 MB  the default     small  488 MB  most accurate, slower
  Then voice.ps1 can listen with Whisper (settings: "voice_engine": "whisper"); it records the microphone with Windows'
  own sound recorder (winmm), so nothing else is needed. Remove: delete tools\voice\whisper.
#>
param([ValidateSet('tiny', 'base', 'small')][string]$Model = 'base')
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$Kit = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$Dir = Join-Path $PSScriptRoot 'whisper'
$Fetch = Join-Path $Kit 'tools/fetch.ps1'
$Models = @{   # https://huggingface.co/api/models/ggerganov/whisper.cpp/tree/main (lfs oid), checked 2026-12-10
    tiny  = @{ File = 'ggml-tiny.en.bin';  Bytes = 77704715;  Sha = '921e4cf8686fdd993dcd081a5da5b6c365bfde1162e72b08d75ac75289920b1f' }
    base  = @{ File = 'ggml-base.en.bin';  Bytes = 147964211; Sha = 'a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002' }
    small = @{ File = 'ggml-small.en.bin'; Bytes = 487614201; Sha = 'c6138d6d58ecc8322097e0f987c32f1be8bb0a18532a3f88f734d1bbf9c41e5d' }
}
New-Item -ItemType Directory -Force $Dir | Out-Null
$start = Get-Date

# 1. whisper.cpp: the newest release that has the Windows build with a published checksum
$cli = Get-ChildItem $Dir -Recurse -Filter 'whisper-cli.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $cli) {
    Write-Host 'Looking for whisper.cpp''s Windows build on GitHub...' -ForegroundColor Cyan
    $rels = Invoke-RestMethod 'https://api.github.com/repos/ggml-org/whisper.cpp/releases?per_page=20' -Headers @{ 'User-Agent' = 'OCC-setup' }
    $pick = foreach ($r in $rels) {
        $a = $r.assets | Where-Object { $_.name -eq 'whisper-bin-x64.zip' -and "$($_.digest)" -match '^sha256:([0-9a-f]{64})$' } | Select-Object -First 1
        if ($a) { [pscustomobject]@{ Tag = $r.tag_name; Url = $a.browser_download_url; Sha = $Matches[1]; Size = $a.size }; break }
    }
    if (-not $pick) { throw 'No whisper.cpp release has whisper-bin-x64.zip with a published SHA-256, so nothing was installed. Try again later.' }
    Write-Host "whisper.cpp $($pick.Tag): $([math]::Round($pick.Size / 1MB, 1)) MB" -ForegroundColor Cyan
    & $Fetch $pick.Url -Out (Join-Path $Kit 'downloads') -Sha256 $pick.Sha -Extract -To (Join-Path $Dir 'bin') -Force
    $cli = Get-ChildItem $Dir -Recurse -Filter 'whisper-cli.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cli) { throw 'The download has no whisper-cli.exe in it.' }
    Set-Content (Join-Path $Dir 'release.txt') "$($pick.Tag) $($pick.Url) sha256:$($pick.Sha)"
    # Keep only what OCC uses (whisper-cli.exe and the DLLs it loads); drop the zip's other programs (test-*, bench,
    # command, stream, wchess, parakeet*, whisper-server/lsp/quantize, main.exe). Fewer unsigned binaries to carry.
    Get-ChildItem $cli.Directory -Filter *.exe -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ne 'whisper-cli.exe' } | Remove-Item -Force -ErrorAction SilentlyContinue
}

# 2. the model, pinned
$m = $Models[$Model]
$mf = Join-Path $Dir $m.File
if (-not ((Test-Path $mf) -and (Get-Item $mf).Length -eq $m.Bytes)) {
    Write-Host "Model $($m.File): $([math]::Round($m.Bytes / 1MB)) MB" -ForegroundColor Cyan
    & $Fetch "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$($m.File)" -Out $mf -Sha256 $m.Sha
}

# 3. does Windows let it run? (Smart App Control can block programs without a known signature)
$o = & { $ErrorActionPreference = 'Continue'; & $cli.FullName -h 2>&1 | ForEach-Object { "$_" } }
if ($LASTEXITCODE -ne 0 -and -not ($o -match 'usage')) {
    Write-Host "whisper-cli.exe is installed but won't run: $(($o | Select-Object -First 2) -join ' ')" -ForegroundColor Red
    try {
        $ev = Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-CodeIntegrity/Operational'; StartTime = $start } -ErrorAction Stop |
              Where-Object { $_.Id -in 3033, 3077, 3089 } | Select-Object -First 2
        if ($ev) { Write-Host 'Windows blocked it (Smart App Control / Code Integrity). Listening stays with the Windows recognizer.' -ForegroundColor Yellow }
    } catch { }
    exit 1
}
[ordered]@{ cli = $cli.FullName.Substring($Kit.Length + 1); model = $mf.Substring($Kit.Length + 1); size = $Model } |
    ConvertTo-Json | Set-Content (Join-Path $Dir 'whisper.json') -Encoding UTF8
Write-Host "Whisper is ready ($Model). Turn it on in OCC: Modules > Voice > Listen with Whisper." -ForegroundColor Green
