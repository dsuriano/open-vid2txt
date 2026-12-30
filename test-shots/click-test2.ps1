Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
# Become DPI-aware so GetWindowRect and mouse_event share physical pixels.
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Dpi {
  [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int value);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
}
"@
[Dpi]::SetProcessDpiAwareness(2) | Out-Null

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Win32 {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extra);
}
"@

function Shot([string]$name) {
  $screen = [System.Windows.Forms.Screen]::PrimaryScreen
  $bmp = New-Object System.Drawing.Bitmap($screen.Bounds.Width, $screen.Bounds.Height)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen(0, 0, 0, 0, $bmp.Size)
  $bmp.Save((Join-Path $PSScriptRoot $name))
  $g.Dispose(); $bmp.Dispose()
  Write-Host "shot $name"
}
function Click([int]$x, [int]$y, [string]$what) {
  [Win32]::SetCursorPos($x, $y) | Out-Null
  Start-Sleep -Milliseconds 200
  [Win32]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
  Start-Sleep -Milliseconds 80
  [Win32]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
  Write-Host "clicked $what at $x,$y"
  Start-Sleep -Milliseconds 1200
}

$p = Get-Process vid2txt | Select-Object -First 1
$rect = New-Object Win32+RECT
[Win32]::GetWindowRect($p.MainWindowHandle, [ref]$rect) | Out-Null
Write-Host "window rect: L=$($rect.Left) T=$($rect.Top) R=$($rect.Right) B=$($rect.Bottom)"
[Win32]::SetForegroundWindow($p.MainWindowHandle) | Out-Null
Start-Sleep -Milliseconds 500

Click ($rect.Right - 40) ($rect.Top + 40) "gear"
Shot "settings.png"

Click ($rect.Left + 35) ($rect.Top + 35) "back"
Shot "main2.png"

Click (($rect.Left + $rect.Right) / 2) (($rect.Top + $rect.Bottom) / 2) "dropzone"
Shot "dialog.png"

[System.Windows.Forms.SendKeys]::SendWait("{ESC}")
Start-Sleep -Milliseconds 800
Shot "after-esc.png"
Write-Host "click-test2 done"
