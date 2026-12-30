# Drag & drop test: simulate a real OS drop via WM_DROPFILES (HDROP),
# the same message a real file drag from Explorer produces.
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class DpiD { [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); }
public class Win32d {
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hgt, bool repaint);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  [DllImport("kernel32.dll")] public static extern IntPtr GlobalAlloc(uint flags, IntPtr bytes);
  [DllImport("kernel32.dll")] public static extern IntPtr GlobalLock(IntPtr h);
  [DllImport("kernel32.dll")] public static extern bool GlobalUnlock(IntPtr h);
  [DllImport("kernel32.dll")] public static extern IntPtr GlobalFree(IntPtr h);
  public static void Drop(IntPtr hwnd, params string[] files) {
    var ms = new System.IO.MemoryStream();
    using (var bw = new System.IO.BinaryWriter(ms)) {
      bw.Write(0); // placeholder for total byte count
      foreach (var f in files) { bw.Write(System.Text.Encoding.Unicode.GetBytes(f)); bw.Write((short)0); }
    }
    byte[] data = ms.ToArray();
    data[0] = (byte)(data.Length & 0xff); data[1] = (byte)((data.Length >> 8) & 0xff);
    data[2] = (byte)((data.Length >> 16) & 0xff); data[3] = (byte)((data.Length >> 24) & 0xff);
    IntPtr h = GlobalAlloc(0x2 | 0x40, (IntPtr)data.Length);
    IntPtr locked = GlobalLock(h);
    Marshal.Copy(data, 0, locked, data.Length);
    GlobalUnlock(h);
    SendMessage(hwnd, 0x0117, IntPtr.Zero, h); // WM_DROPFILES
    GlobalFree(h);
  }
}
"@
[DpiD]::SetProcessDpiAwareness(2) | Out-Null

$root = Split-Path $PSScriptRoot -Parent
$mp4 = Join-Path $root "models-test\jfk.mp4"
$txt = Join-Path $root "models-test\jfk.txt"

$p = Get-Process vid2txt -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $p) { Start-Process (Join-Path $root "src-tauri\target\release\vid2txt.exe"); Start-Sleep -Seconds 5; $p = Get-Process vid2txt | Select-Object -First 1 }
$h = $p.MainWindowHandle
$el = [System.Windows.Automation.AutomationElement]::FromHandle($h)
$el.SetFocus()
[Win32d]::ShowWindow($h, 9) | Out-Null
[Win32d]::MoveWindow($h, 1400, 500, 800, 830, $true) | Out-Null
Start-Sleep -Milliseconds 800

Remove-Item $txt -ErrorAction SilentlyContinue
Write-Host "dropping $mp4 via WM_DROPFILES"
[Win32d]::Drop($h, $mp4)
Start-Sleep -Seconds 20
if (Test-Path $txt) { Write-Host "PASS: drop transcribed -> jfk.txt"; Get-Content $txt | Select-Object -First 2 } else { Write-Host "FAIL: no jfk.txt after drop" }
Start-Sleep -Seconds 6

# Invalid file drop: should show error, not crash.
Write-Host "dropping invalid file (notes.txt)"
[Win32d]::Drop($h, (Join-Path $root "models-test\notes.txt"))
Start-Sleep -Seconds 3
Write-Host "app still alive: $([bool](Get-Process vid2txt -ErrorAction SilentlyContinue))"
Write-Host "drag-test done"
