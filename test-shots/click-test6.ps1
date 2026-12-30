Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Dpi6 { [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); }
public class Win32f {
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hgt, bool repaint);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint data, UIntPtr e);
}
"@
[Dpi6]::SetProcessDpiAwareness(2) | Out-Null

function Shot([string]$name) {
  $s = [System.Windows.Forms.Screen]::PrimaryScreen
  $bmp = New-Object System.Drawing.Bitmap($s.Bounds.Width, $s.Bounds.Height)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen(0, 0, 0, 0, $bmp.Size)
  $bmp.Save((Join-Path $PSScriptRoot $name))
  $g.Dispose(); $bmp.Dispose()
  Write-Host "shot $name"
}

$p = Get-Process vid2txt | Select-Object -First 1
$h = $p.MainWindowHandle
$el = [System.Windows.Automation.AutomationElement]::FromHandle($h)
$el.SetFocus()
[Win32f]::ShowWindow($h, 9) | Out-Null
[Win32f]::MoveWindow($h, 1400, 500, 800, 830, $true) | Out-Null
Start-Sleep -Milliseconds 800

# Click the dropzone centre (window is now at 1400,500 800x830 physical).
[Win32f]::SetCursorPos(1800, 915) | Out-Null
Start-Sleep -Milliseconds 200
[Win32f]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 80
[Win32f]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
Write-Host "clicked dropzone centre"
Start-Sleep -Milliseconds 1500
Shot "dialog2.png"

# Type the file path into the native Open dialog.
[System.Windows.Forms.SendKeys]::SendWait("{LALT}d")  # focus address bar
Start-Sleep -Milliseconds 400
[System.Windows.Forms.SendKeys]::SendWait("C:\Users\david\vid2txt-tauri\models-test\jfk.mp4")
Start-Sleep -Milliseconds 400
[System.Windows.Forms.SendKeys]::SendWait("{ENTER}")
Write-Host "selected jfk.mp4"
Start-Sleep -Seconds 25
Shot "transcribing.png"
Start-Sleep -Seconds 15
Shot "done.png"
Write-Host "click-test6 done"
Get-Process vid2txt -ErrorAction SilentlyContinue | Select-Object Id, MainWindowTitle | Format-List
