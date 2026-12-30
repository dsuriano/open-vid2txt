param([string]$Out = "main.png")
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
$screen = [System.Windows.Forms.Screen]::PrimaryScreen
$bitmap = New-Object System.Drawing.Bitmap($screen.Bounds.Width, $screen.Bounds.Height)
$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
$graphics.CopyFromScreen(0, 0, 0, 0, $bitmap.Size)
$bitmap.Save((Join-Path $PSScriptRoot $Out))
$graphics.Dispose(); $bitmap.Dispose()
Write-Host "saved $Out $($screen.Bounds.Width)x$($screen.Bounds.Height)"
