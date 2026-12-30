Add-Type @"
using System;
using System.Runtime.InteropServices;
public class DpiMv { [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); }
public class Win32mv {
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hgt, bool repaint);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
}
public struct RECT { public int Left, Top, Right, Bottom; }
"@
[DpiMv]::SetProcessDpiAwareness(2) | Out-Null
$p = Get-Process vid2txt | Select-Object -First 1
$h = $p.MainWindowHandle
Write-Host "hwnd=$h pid=$($p.Id)"
$r0 = New-Object RECT; [Win32mv]::GetWindowRect($h, [ref]$r0) | Out-Null
Write-Host "before: $($r0.Left),$($r0.Top) $($r0.Right),$($r0.Bottom)"
$ok1 = [Win32mv]::ShowWindow($h, 9)
Write-Host "ShowWindow(9) -> $ok1"
$ok2 = [Win32mv]::MoveWindow($h, 1400, 500, 800, 830, $true)
Write-Host "MoveWindow -> $ok2"
Start-Sleep -Milliseconds 500
$r1 = New-Object RECT; [Win32mv]::GetWindowRect($h, [ref]$r1) | Out-Null
Write-Host "after: $($r1.Left),$($r1.Top) $($r1.Right),$($r1.Bottom)"
