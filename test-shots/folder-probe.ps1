Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Win32f2 {
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint data, UIntPtr e);
}
"@
# Folder box: click inside it, type path, then click Select Folder button.
[Win32f2]::SetCursorPos(2400, 1521) | Out-Null; Start-Sleep -Milliseconds 300
[Win32f2]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 100
[Win32f2]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 400
[System.Windows.Forms.SendKeys]::SendWait('C:\Users\david\vid2txt-tauri\models-test\out-test')
Start-Sleep -Milliseconds 500
[Win32f2]::SetCursorPos(2944, 1568) | Out-Null; Start-Sleep -Milliseconds 300
[Win32f2]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 100
[Win32f2]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Seconds 2
$s = Get-Content "$env:APPDATA\com.dsuriano.vid2txt\settings.json" -Raw | ConvertFrom-Json
Write-Host "settings output_dir: $($s.output_dir)"
