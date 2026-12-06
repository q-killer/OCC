<#
  office-com.ps1 - save a document as PDF with Microsoft Office, when Office is installed (best fidelity). Used by
  office.py to-pdf/convert. Opens the file read-only in a hidden Word, Excel or PowerPoint, saves a PDF, and closes
  the program again. No admin; it uses the person's own Office. Exit 3 = this kind of Office program isn't installed.
    powershell -ExecutionPolicy Bypass -File tools\office-com.ps1 -In report.docx -Out report.pdf
#>
param([Parameter(Mandatory)][string]$In, [Parameter(Mandatory)][string]$Out)
$ErrorActionPreference = 'Stop'
$in = (Resolve-Path -LiteralPath $In).Path
$out = [IO.Path]::GetFullPath($Out)
$kind = switch -Regex ([IO.Path]::GetExtension($in).ToLower()) {
    '^\.(doc|docx|docm|dot|dotx|rtf|odt|txt|htm|html|xml)$' { 'Word' }
    '^\.(xls|xlsx|xlsm|xlsb|ods|csv)$' { 'Excel' }
    '^\.(ppt|pptx|pptm|odp)$' { 'PowerPoint' }
    default { throw "Office doesn't open $([IO.Path]::GetExtension($in)) files." }
}
try { $app = New-Object -ComObject "$kind.Application" } catch { Write-Host "Microsoft $kind is not installed."; exit 3 }
try {
    switch ($kind) {
        'Word' {
            $app.Visible = $false; $app.DisplayAlerts = 0
            $doc = $app.Documents.Open($in, $false, $true, $false)          # ConfirmConversions, ReadOnly, AddToRecentFiles
            try { $doc.SaveAs2($out, 17) } finally { $doc.Close(0) }        # 17 = PDF; close without saving the original
        }
        'Excel' {
            $app.Visible = $false; $app.DisplayAlerts = $false
            $wb = $app.Workbooks.Open($in, 0, $true)                         # UpdateLinks = no, ReadOnly
            try { $wb.ExportAsFixedFormat(0, $out) } finally { $wb.Close($false) }
        }
        'PowerPoint' {
            $p = $app.Presentations.Open($in, -1, 0, 0)                      # ReadOnly, Untitled = no, no window
            try { $p.SaveAs($out, 32) } finally { $p.Close() }               # 32 = PDF
        }
    }
} finally {
    try { $app.Quit() } catch { }
    [void][Runtime.InteropServices.Marshal]::ReleaseComObject($app)
}
if (-not (Test-Path -LiteralPath $out)) { throw "Office did not write $out." }
Write-Host "Saved $out with Microsoft $kind."
