# Multi-file + invalid-file drag tests (real mouse drags from Explorer).
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class DpiX { [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); }
public class Win32x {
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hgt, bool repaint);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint data, UIntPtr e);
  [DllImport("user32.dll")] public static extern bool GetKeyState(int v);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
}
"@
[DpiX]::SetProcessDpiAwareness(2) | Out-Null

$root = Split-Path $PSScriptRoot -Parent
$dir = Join-Path $root "models-test"
Copy-Item (Join-Path $dir "jfk.mp4") (Join-Path $dir "drag-a.mp4") -Force
Copy-Item (Join-Path $dir "jfk.wav") (Join-Path $dir "drag-b.wav") -Force
Remove-Item (Join-Path $dir "drag-a.txt"), (Join-Path $dir "drag-b.txt") -ErrorAction SilentlyContinue

function Drag-File($name, $dstX, $dstY) {
  Start-Process explorer.exe -ArgumentList "/select,`"$dir\$name`""
  Start-Sleep -Seconds 3
  $exp = [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
    [System.Windows.Automation.TreeScope]::Children,
    (New-Object System.Windows.Automation.PropertyCondition(
      [System.Windows.Automation.AutomationElement]::ClassNameProperty, "CabinetWClass"))).Item(0)
  $item = $exp.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
    (New-Object System.Windows.Automation.PropertyCondition(
      [System.Windows.Automation.AutomationElement]::NameProperty, $name)))
  if (-not $item) { Write-Host "FAIL: $name not found"; return $false }
  $r = $item.Current.BoundingRectangle
  $sx = [int]($r.X + 40); $sy = [int]($r.Y + $r.Height / 2)
  [Win32x]::SetCursorPos($sx, $sy) | Out-Null; Start-Sleep -Milliseconds 300
  [Win32x]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
  Start-Sleep -Milliseconds 500
  [Win32x]::SetCursorPos($sx + 15, $sy + 10) | Out-Null; Start-Sleep -Milliseconds 400
  for ($i = 1; $i -le 12; $i++) {
    [Win32x]::SetCursorPos([int]($sx + ($dstX - $sx) * $i / 12), [int]($sy + ($dstY - $sy) * $i / 12)) | Out-Null
    Start-Sleep -Milliseconds 120
  }
  Start-Sleep -Milliseconds 400
  [Win32x]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
  return $true
}

$p = Get-Process vid2txt -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $p) { Start-Process (Join-Path $root "src-tauri\target\release\vid2txt.exe"); Start-Sleep -Seconds 5; $p = Get-Process vid2txt | Select-Object -First 1 }
$h = $p.MainWindowHandle
[Win32x]::ShowWindow($h, 9) | Out-Null
[Win32x]::MoveWindow($h, 1400, 500, 800, 830, $true) | Out-Null
Start-Sleep -Milliseconds 800

# Multi-file: select both with Ctrl+click, verify both selected, drag from drag-a.
Start-Process explorer.exe -ArgumentList "/select,`"$dir\drag-a.mp4`""
Start-Sleep -Seconds 3
$exp = [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
  [System.Windows.Automation.TreeScope]::Children,
  (New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::ClassNameProperty, "CabinetWClass"))).Item(0)
$itemB = $exp.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
  (New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::NameProperty, "drag-b.wav")))
$rb = $itemB.Current.BoundingRectangle
[Win32x]::SetCursorPos([int]($rb.X + 40), [int]($rb.Y + $rb.Height / 2)) | Out-Null
[Win32x]::keybd_event(0x11, 0, 0, [UIntPtr]::Zero)  # Ctrl down
Start-Sleep -Milliseconds 150
[Win32x]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 100
[Win32x]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
[Win32x]::keybd_event(0x11, 0, 2, [UIntPtr]::Zero)  # Ctrl up
Start-Sleep -Milliseconds 300
foreach ($n in @("drag-a.mp4", "drag-b.wav")) {
  $it = $exp.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
    (New-Object System.Windows.Automation.PropertyCondition(
      [System.Windows.Automation.AutomationElement]::NameProperty, $n)))
  $sel = $it.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  Write-Host "$n selected: $($sel.Current.IsSelected)"
}
$itemA = $exp.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
  (New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::NameProperty, "drag-a.mp4")))
$ra = $itemA.Current.BoundingRectangle
$sx = [int]($ra.X + 40); $sy = [int]($ra.Y + $ra.Height / 2)
[Win32x]::SetCursorPos($sx, $sy) | Out-Null; Start-Sleep -Milliseconds 300
[Win32x]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 500
[Win32x]::SetCursorPos($sx + 15, $sy + 10) | Out-Null; Start-Sleep -Milliseconds 400
for ($i = 1; $i -le 12; $i++) {
  [Win32x]::SetCursorPos([int]($sx + (1800 - $sx) * $i / 12), [int]($sy + (915 - $sy) * $i / 12)) | Out-Null
  Start-Sleep -Milliseconds 120
}
Start-Sleep -Milliseconds 400
[Win32x]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
Write-Host "multi drag done"
Start-Sleep -Seconds 30
Write-Host "drag-a.txt: $(Test-Path (Join-Path $dir 'drag-a.txt'))  drag-b.txt: $(Test-Path (Join-Path $dir 'drag-b.txt'))"

# Invalid file drag.
Drag-File "notes.txt" 1800 915
Start-Sleep -Seconds 3
Write-Host "app alive after invalid drop: $([bool](Get-Process vid2txt -ErrorAction SilentlyContinue))"
Write-Host "drag-multi done"
