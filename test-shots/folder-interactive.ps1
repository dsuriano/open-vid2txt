Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class DpiF { [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); }
public class Win32f {
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint data, UIntPtr e);
}
"@
[DpiF]::SetProcessDpiAwareness(2) | Out-Null
$p = Get-Process vid2txt | Select-Object -First 1
$el = [System.Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle)
$all = $el.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition)
$ob = $all | Where-Object { $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Button -and $_.Current.Name -like '*Output folder*' } | Select-Object -First 1
$ob.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
Start-Sleep -Seconds 2
$uiaRoot = [System.Windows.Automation.AutomationElement]::RootElement
$dlg = $uiaRoot.FindAll([System.Windows.Automation.TreeScope]::Descendants,
  (New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::NameProperty, "Select Folder"))) |
  Where-Object { $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Window } | Select-Object -First 1
$inner = $dlg.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition)
$fr = ($inner | Where-Object { $_.Current.Name -eq "Folder:" } | Select-Object -First 1).Current.BoundingRectangle
Write-Host "folder label rect=$fr"
[Win32f]::SetCursorPos([int]($fr.X + $fr.Width + 300), [int]($fr.Y + $fr.Height / 2)) | Out-Null; Start-Sleep -Milliseconds 300
[Win32f]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 100
[Win32f]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 400
[System.Windows.Forms.SendKeys]::SendWait("C:\Users\david\vid2txt-tauri\models-test\out-test")
Start-Sleep -Seconds 1
$s = [System.Windows.Forms.Screen]::PrimaryScreen
$bmp = New-Object System.Drawing.Bitmap($s.Bounds.Width, $s.Bounds.Height)
$g = [System.Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen(0, 0, 0, 0, $bmp.Size)
$bmp.Save((Join-Path $PSScriptRoot "folder-typed.png")); $g.Dispose(); $bmp.Dispose()
Write-Host "shot saved"
