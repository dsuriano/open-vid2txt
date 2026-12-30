Add-Type -AssemblyName UIAutomationClient
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class DpiX2 { [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); }
"@
[DpiX2]::SetProcessDpiAwareness(2) | Out-Null
Start-Process explorer.exe -ArgumentList "/select,`"C:\Users\david\vid2txt-tauri\models-test\jfk.mp4`""
Start-Sleep -Seconds 3
$wins = [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
  [System.Windows.Automation.TreeScope]::Children,
  (New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::ClassNameProperty, "CabinetWClass")))
Write-Host "CabinetWClass windows: $($wins.Count)"
for ($i = 0; $i -lt $wins.Count; $i++) {
  $w = $wins.Item($i)
  $item = $w.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
    (New-Object System.Windows.Automation.PropertyCondition(
      [System.Windows.Automation.AutomationElement]::NameProperty, "jfk.mp4")))
  $sel = ""
  if ($item) {
    try { $sel = "selected=" + $item.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Current.IsSelected } catch { $sel = "no SelectionItemPattern" }
  }
  Write-Host "[$i] hwnd=$($w.Current.NativeWindowHandle) visible=$($w.Current.IsEnabled) rect=$($w.Current.BoundingRectangle) hasItem=$($null -ne $item) $sel"
  if ($item) { Write-Host "     item rect: $($item.Current.BoundingRectangle)" }
}
