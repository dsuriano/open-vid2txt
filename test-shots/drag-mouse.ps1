# Real mouse drag: Explorer file icon -> vid2txt window.
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class DpiM { [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); }
public class Win32m {
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hgt, bool repaint);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint data, UIntPtr e);
  [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
  public struct POINT { public int X; public int Y; }
}
"@
[DpiM]::SetProcessDpiAwareness(2) | Out-Null

$root = Split-Path $PSScriptRoot -Parent
$mp4 = Join-Path $root "models-test\jfk.mp4"
$txt = Join-Path $root "models-test\jfk.txt"

$p = Get-Process vid2txt -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $p) { Start-Process (Join-Path $root "src-tauri\target\release\vid2txt.exe"); Start-Sleep -Seconds 5; $p = Get-Process vid2txt | Select-Object -First 1 }
$h = $p.MainWindowHandle
[Win32m]::ShowWindow($h, 9) | Out-Null
[Win32m]::MoveWindow($h, 1400, 500, 800, 830, $true) | Out-Null
Start-Sleep -Milliseconds 800

Remove-Item $txt -ErrorAction SilentlyContinue
Start-Process explorer.exe -ArgumentList "/select,`"$mp4`""
Start-Sleep -Seconds 3

# Find the Explorer window for this folder and the jfk.mp4 item.
$exp = [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
  [System.Windows.Automation.TreeScope]::Children,
  (New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::ClassNameProperty, "CabinetWClass"))).Item(0)
$cond = New-Object System.Windows.Automation.PropertyCondition(
  [System.Windows.Automation.AutomationElement]::NameProperty, "jfk.mp4")
$item = $exp.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
if (-not $item) { Write-Host "FAIL: jfk.mp4 item not found in Explorer"; exit 1 }
$r = $item.Current.BoundingRectangle
Write-Host "jfk.mp4 at x=$($r.X) y=$($r.Y) w=$($r.Width) h=$($r.Height)"
$srcX = [int]($r.X + 40); $srcY = [int]($r.Y + $r.Height / 2)  # name column, not row centre
$dstX = 1800; $dstY = 915  # app window centre

[Win32m]::SetCursorPos($srcX, $srcY) | Out-Null; Start-Sleep -Milliseconds 300
[Win32m]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)  # left down
Start-Sleep -Milliseconds 500
# Nudge to start the drag, then screenshot to confirm a drag ghost exists.
[Win32m]::SetCursorPos($srcX + 15, $srcY + 10) | Out-Null
Start-Sleep -Milliseconds 500
$s = [System.Windows.Forms.Screen]::PrimaryScreen
$bmp = New-Object System.Drawing.Bitmap($s.Bounds.Width, $s.Bounds.Height)
$g = [System.Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen(0, 0, 0, 0, $bmp.Size)
$bmp.Save((Join-Path $PSScriptRoot "drag-mid.png")); $g.Dispose(); $bmp.Dispose()
Write-Host "shot drag-mid.png"
$steps = 12
for ($i = 1; $i -le $steps; $i++) {
  $x = [int]($srcX + ($dstX - $srcX) * $i / $steps)
  $y = [int]($srcY + ($dstY - $srcY) * $i / $steps)
  [Win32m]::SetCursorPos($x, $y) | Out-Null
  Start-Sleep -Milliseconds 120
}
Start-Sleep -Milliseconds 400
[Win32m]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)  # left up
Write-Host "dropped at ($dstX,$dstY)"
Start-Sleep -Seconds 20
if (Test-Path $txt) { Write-Host "PASS: real drag transcribed -> jfk.txt"; Get-Content $txt | Select-Object -First 2 } else { Write-Host "FAIL: no jfk.txt after real drag" }
