# screenshot-win.ps1 - Windows part of screenshot.ps1: the clipboard picture, or the whole screen, saved as PNG.
param([Parameter(Mandatory)][string]$Out, [string]$Capture = '')
$ErrorActionPreference = 'Stop'
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $bmp = $null
    if ($Capture -eq 'now') {
        $b = [Windows.Forms.SystemInformation]::VirtualScreen
        $bmp = New-Object Drawing.Bitmap $b.Width, $b.Height
        $g = [Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size); $g.Dispose()
    } else {
        $bmp = [Windows.Forms.Clipboard]::GetImage()                      # Windows PowerShell runs single-threaded (STA): clipboard works
        if (-not $bmp) { throw 'No picture on the clipboard. Press Win+Shift+S, select the area, then ask again (or ask it to take a screenshot now).' }
    }
    # Big screens make big pictures; 1920 wide is plenty to read and much faster for the model.
    if ($bmp.Width -gt 1920) {
        $h = [int]($bmp.Height * 1920 / $bmp.Width)
        $small = New-Object Drawing.Bitmap 1920, $h
        $g = [Drawing.Graphics]::FromImage($small); $g.InterpolationMode = 'HighQualityBicubic'; $g.DrawImage($bmp, 0, 0, 1920, $h); $g.Dispose()
        $bmp.Dispose(); $bmp = $small
    }
    $bmp.Save($Out, [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
