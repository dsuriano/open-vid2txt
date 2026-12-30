Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Dpi3 { [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); }
public class Win32c {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hgt, bool repaint);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint data, UIntPtr e);
}
"@
[Dpi3]::SetProcessDpiAwareness(2) | Out-Null

function Shot([string]$name) {
  $s = [System.Windows.Forms.Screen]::PrimaryScreen
  $bmp = New-Object System.Drawing.Bitmap($s.Bounds.Width, $s.Bounds.Height)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen(0, 0, 0, 0, $bmp.Size)
  $bmp.Save((Join-Path $PSScriptRoot $name))
  $g.Dispose(); $bmp.Dispose()
  Write-Host "shot $name"
}
function Click([int]$x, [int]$y, [string]$what) {
  [Win32c]::SetCursorPos($x, $y) | Out-Null
  Start-Sleep -Milliseconds 200
  [Win32c]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
  Start-Sleep -Milliseconds 80
  [Win32c]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
  Write-Host "clicked $what at $x,$y"
  Start-Sleep -Milliseconds 1200
}
function RectOf($h) {
  $r = New-Object Win32c+RECT
  [Win32c]::GetWindowRect($h, [ref]$r) | Out-Null
  return $r
}

$p = Get-Process vid2txt | Select-Object -First 1
$h = $p.MainWindowHandle
[Win32c]::ShowWindow($h, 9) | Out-Null
# Place fully on-screen: physical pixels (3840x2160 screen), 800x830 window.
[Win32c]::MoveWindow($h, 1400, 500, 800, 830, $true) | Out-Null
Start-Sleep -Milliseconds 500
[Win32c]::SetForegroundWindow($h) | Out-Null
$r = RectOf $h
Write-Host "rect after move: L=$($r.Left) T=$($r.Top) R=$($r.Right) B=$($r.Bottom)"
Shot "moved.png"

Click ($r.Right - 40) ($r.Top + 40) "gear"
Shot "settings.png"

$r = RectOf $h
Click ($r.Left + 35) ($r.Top + 35) "back"
Shot "main2.png"

$r = RectOf $h
Click (($r.Left + $r.Right) / 2) (($r.Top + $r.Bottom) / 2) "dropzone"
Shot "dialog.png"

[System.Windows.Forms.SendKeys]::SendWait("{ESC}")
Start-Sleep -Milliseconds 800
Shot "after-esc.png"
Write-Host "click-test3 done"
