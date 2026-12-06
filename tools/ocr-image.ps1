<#
  ocr-image.ps1 - read the text in picture files (PNG, JPG, TIFF, BMP) with Windows' own OCR engine. Read-only,
  no admin, no network, nothing installed: Windows.Media.Ocr, the engine Windows itself uses (Snipping Tool, Photos).
  Used by office.py for scanned PDFs and images; also on its own:
    powershell -ExecutionPolicy Bypass -File tools\ocr-image.ps1 scan1.png scan2.jpg          text of each
    ... -Json                                                                                    [{file, text, lines}]
  Needs Windows PowerShell 5.1 (Windows OCR is not reachable from PowerShell 7) and an OCR language for the
  display language (Settings > Time & language > Language).
#>
param([switch]$Json, [Parameter(ValueFromRemainingArguments)][string[]]$Paths)
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'OCR needs Windows PowerShell 5.1 (powershell.exe), not PowerShell 7.' }
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
$null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
$null = [Windows.Foundation.IAsyncOperation`1, Windows.Foundation, ContentType = WindowsRuntime]
$null = [Windows.Graphics.Imaging.SoftwareBitmap, Windows.Foundation, ContentType = WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics, ContentType = WindowsRuntime]
$null = [Windows.Storage.Streams.RandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
function Wait-WinRT($op, [Type]$type) { $t = $asTask.MakeGenericMethod($type).Invoke($null, @($op)); $null = $t.Wait(-1); $t.Result }
$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
if (-not $engine) { throw 'Windows has no OCR language for your display language (Settings > Time & language > Language: add its language features).' }

$results = foreach ($p in $Paths) {
    $full = (Resolve-Path -LiteralPath $p).Path
    $file = Wait-WinRT ([Windows.Storage.StorageFile]::GetFileFromPathAsync($full)) ([Windows.Storage.StorageFile])
    $stream = Wait-WinRT ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
    try {
        $decoder = Wait-WinRT ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $bmp = Wait-WinRT ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        if ([math]::Max($bmp.PixelWidth, $bmp.PixelHeight) -gt [Windows.Media.Ocr.OcrEngine]::MaxImageDimension) {
            Write-Warning "$p is larger than Windows OCR reads ($([Windows.Media.Ocr.OcrEngine]::MaxImageDimension) px); render it smaller."
        }
        $res = Wait-WinRT ($engine.RecognizeAsync($bmp)) ([Windows.Media.Ocr.OcrResult])
        $lines = @($res.Lines | ForEach-Object { [string]$_.Text })
        [ordered]@{ file = $full; text = ($lines -join "`n"); lines = $lines.Count }
    } finally { $stream.Dispose() }
}
if ($Json) { ConvertTo-Json @($results) -Depth 3 -Compress }
else { foreach ($r in $results) { if (@($results).Count -gt 1) { "== $($r.file)" }; $r.text } }
