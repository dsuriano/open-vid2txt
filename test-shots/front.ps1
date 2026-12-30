Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Dpi2 { [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); }
public class Win32b {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
}
"@
[Dpi2]::SetProcessDpiAwareness(2) | Out-Null
$p = Get-Process vid2txt | Select-Object -First 1
$h = $p.MainWindowHandle
Write-Host "hwnd=$h visible=$([Win32b]::IsWindowVisible($h)) iconic=$([Win32b]::IsIconic($h))"
$r = New-Object Win32b+RECT
[Win32b]::GetWindowRect($h, [ref]$r) | Out-Null
Write-Host "rect L=$($r.Left) T=$($r.Top) R=$($r.Right) B=$($r.Bottom)"
[Win32b]::ShowWindow($h, 9) | Out-Null  # SW_RESTORE
Start-Sleep -Milliseconds 300
[Win32b]::BringWindowToTop($h) | Out-Null
[Win32b]::SetForegroundWindow($h) | Out-Null
Start-Sleep -Milliseconds 1000
$screen = [System.Windows.Forms.Screen]::PrimaryScreen
$bmp = New-Object System.Drawing.Bitmap($screen.Bounds.Width, $screen.Bounds.Height)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen(0, 0, 0, 0, $bmp.Size)
$bmp.Save((Join-Path $PSScriptRoot "front.png"))
Write-Host "saved front.png $($screen.Bounds.Width)x$($screen.Bounds.Height)"
