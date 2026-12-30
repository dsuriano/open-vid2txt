Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class DpiP { [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); }
public class Win32p {
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hgt, bool repaint);
}
"@
[DpiP]::SetProcessDpiAwareness(2) | Out-Null
$p = Get-Process vid2txt -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $p) { Start-Process "C:\Users\david\vid2txt-tauri\src-tauri\target\release\vid2txt.exe"; Start-Sleep -Seconds 5; $p = Get-Process vid2txt | Select-Object -First 1 }
$h = $p.MainWindowHandle
$el = [System.Windows.Automation.AutomationElement]::FromHandle($h)
[Win32p]::ShowWindow($h, 9) | Out-Null
[Win32p]::MoveWindow($h, 1400, 500, 800, 830, $true) | Out-Null
Start-Sleep -Milliseconds 800
$btn = $el.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
  (New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::NameProperty, "Settings")))
Add-Type @"
using System; using System.Runtime.InteropServices;
public class Win32c { [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y); [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint data, UIntPtr e); }
"@
$r = $btn.Current.BoundingRectangle
[Win32c]::SetCursorPos([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2)) | Out-Null
[Win32c]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 100
[Win32c]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Seconds 3
$all = $el.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition)
foreach ($e in $all) {
  $t = $e.Current.ControlType.ProgrammaticName -replace "ControlType", ""
  if ($t -in @("ComboBox","CheckBox","Edit","Button","Text")) {
    $patterns = ""
    foreach ($pid in $e.GetSupportedPatterns()) { $patterns += "$($pid.ProgrammaticName) " }
    Write-Host "$t Name='$($e.Current.Name)' Enabled=$($e.Current.IsEnabled) patterns: $patterns"
  }
}
