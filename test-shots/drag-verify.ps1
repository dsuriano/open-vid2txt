Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class DpiV { [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); }
public class Win32v {
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hgt, bool repaint);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint data, UIntPtr e);
}
public struct RECT { public int Left, Top, Right, Bottom; }
"@
[DpiV]::SetProcessDpiAwareness(2) | Out-Null
$root = Split-Path $PSScriptRoot -Parent
$p = Get-Process vid2txt -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $p) { Start-Process (Join-Path $root "src-tauri\target\release\vid2txt.exe"); Start-Sleep -Seconds 5; $p = Get-Process vid2txt | Select-Object -First 1 }
$h = $p.MainWindowHandle
[Win32v]::ShowWindow($h, 9) | Out-Null
$mv = [Win32v]::MoveWindow($h, 1400, 500, 800, 830, $true)
Start-Sleep -Milliseconds 500
$r = New-Object RECT; [Win32v]::GetWindowRect($h, [ref]$r) | Out-Null
Write-Host "MoveWindow=$mv rect=$($r.Left),$($r.Top) $($r.Right),$($r.Bottom)"
Remove-Item (Join-Path $root "models-test\jfk.txt") -ErrorAction SilentlyContinue
Start-Process explorer.exe -ArgumentList "/select,`"$root\models-test\jfk.mp4`""
Start-Sleep -Seconds 3
# Move Explorer to the top-left so it can't cover the vid2txt drop target.
$expEl = [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
  [System.Windows.Automation.TreeScope]::Children,
  (New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::ClassNameProperty, "CabinetWClass"))).Item(0)
[Win32v]::MoveWindow($expEl.Current.NativeWindowHandle, 0, 0, 1300, 1000, $true) | Out-Null
Start-Sleep -Milliseconds 500
$exp = [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
  [System.Windows.Automation.TreeScope]::Children,
  (New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::ClassNameProperty, "CabinetWClass"))).Item(0)
$item = $exp.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
  (New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::NameProperty, "jfk.mp4")))
$br = $item.Current.BoundingRectangle
Write-Host "jfk.mp4 rect x=$($br.X) y=$($br.Y) w=$($br.Width) h=$($br.Height)"
$sx = [int]($br.X + 40); $sy = [int]($br.Y + $br.Height / 2)
[Win32v]::SetCursorPos($sx, $sy) | Out-Null; Start-Sleep -Milliseconds 300
[Win32v]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 500
[Win32v]::SetCursorPos($sx + 15, $sy + 10) | Out-Null; Start-Sleep -Milliseconds 400
for ($i = 1; $i -le 12; $i++) {
  [Win32v]::SetCursorPos([int]($sx + (2000 - $sx) * $i / 12), [int]($sy + (1200 - $sy) * $i / 12)) | Out-Null
  Start-Sleep -Milliseconds 120
}
Start-Sleep -Milliseconds 400
$r2 = New-Object RECT; [Win32v]::GetWindowRect($h, [ref]$r2) | Out-Null
Write-Host "rect before drop: $($r2.Left),$($r2.Top) $($r2.Right),$($r2.Bottom) drop at 2000,1200 inside: $(2000 -ge $r2.Left -and 2000 -le $r2.Right -and 1200 -ge $r2.Top -and 1200 -le $r2.Bottom)"
[Win32v]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Seconds 20
Write-Host "jfk.txt exists: $(Test-Path (Join-Path $root 'models-test\jfk.txt'))"
Write-Host "history exists: $(Test-Path "$env:APPDATA\com.dsuriano.vid2txt\history.json")"
