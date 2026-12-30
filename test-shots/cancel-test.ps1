# Cancel test: drag the 54-min meeting WAV into the release build with
# CPU mode (whisper base.en, gpu off), then click Cancel while it runs.
# Success = history entry with status "cancelled" and no .txt produced.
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
$src = "C:\Users\david\transcribe"
Get-Process vid2txt -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Process (Join-Path $root "src-tauri\target\release\vid2txt.exe") -WorkingDirectory $root
Start-Sleep -Seconds 5
$p = Get-Process vid2txt | Select-Object -First 1
$h = $p.MainWindowHandle
[Win32v]::ShowWindow($h, 9) | Out-Null
[Win32v]::MoveWindow($h, 1400, 500, 800, 830, $true) | Out-Null
Start-Sleep -Milliseconds 500
Remove-Item (Join-Path $src "meeting-1797010159749-mixed.txt") -ErrorAction SilentlyContinue
Start-Process explorer.exe -ArgumentList "/select,`"$src\meeting-1797010159749-mixed.wav`""
Start-Sleep -Seconds 3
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
    [System.Windows.Automation.AutomationElement]::NameProperty, "meeting-1797010159749-mixed.wav")))
$br = $item.Current.BoundingRectangle
$sx = [int]($br.X + 40); $sy = [int]($br.Y + $br.Height / 2)
[Win32v]::SetCursorPos($sx, $sy) | Out-Null; Start-Sleep -Milliseconds 300
[Win32v]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 500
[Win32v]::SetCursorPos($sx + 15, $sy + 10) | Out-Null; Start-Sleep -Milliseconds 400
for ($i = 1; $i -le 12; $i++) {
  [Win32v]::SetCursorPos([int]($sx + (2000 - $sx) * $i / 12), [int]($sy + (1200 - $sy) * $i / 12)) | Out-Null
  Start-Sleep -Milliseconds 120
}
Start-Sleep -Milliseconds 400
[Win32v]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
# Wait until the app window shows a Cancel button (UIA), then click it.
$clicked = $false
for ($i = 0; $i -lt 30; $i++) {
  Start-Sleep -Seconds 2
  $win = [System.Windows.Automation.AutomationElement]::FromHandle($h)
  $btn = $win.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
    (New-Object System.Windows.Automation.PropertyCondition(
      [System.Windows.Automation.AutomationElement]::NameProperty, "Cancel")))
  if ($btn) {
    $r = $btn.Current.BoundingRectangle
    [Win32v]::SetCursorPos([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2)) | Out-Null
    [Win32v]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 100
    [Win32v]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
    $clicked = $true
    Write-Host "Cancel clicked at $($r.X),$($r.Y)"
    break
  }
}
Write-Host "cancel button clicked: $clicked"
# The batch should return quickly after cancel.
Start-Sleep -Seconds 15
$hist = Get-Content "$env:APPDATA\com.dsuriano.vid2txt\history.json" -Raw | ConvertFrom-Json
Write-Host "history[0]: engine=$($hist[0].engine) model=$($hist[0].model_id) status=$($hist[0].status)"
Write-Host "txt produced: $(Test-Path (Join-Path $src 'meeting-1797010159749-mixed.txt'))"
Write-Host "cancel-test done"
