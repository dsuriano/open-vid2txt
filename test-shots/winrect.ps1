Add-Type @"
using System;
using System.Runtime.InteropServices;
public class W {
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
}
public struct RECT { public int Left, Top, Right, Bottom; }
"@
$p = Get-Process vid2txt -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $p) { Write-Host "no vid2txt process"; exit 1 }
$r = New-Object RECT
[W]::GetWindowRect($p.MainWindowHandle, [ref]$r) | Out-Null
Write-Host "app window: left=$($r.Left) top=$($r.Top) right=$($r.Right) bottom=$($r.Bottom) visible=$([W]::IsWindowVisible($p.MainWindowHandle)) pid=$($p.Id)"
