Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Dpi5 { [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); }
public class Win32e {
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hgt, bool repaint);
}
"@
[Dpi5]::SetProcessDpiAwareness(2) | Out-Null

function Shot([string]$name) {
  $s = [System.Windows.Forms.Screen]::PrimaryScreen
  $bmp = New-Object System.Drawing.Bitmap($s.Bounds.Width, $s.Bounds.Height)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen(0, 0, 0, 0, $bmp.Size)
  $bmp.Save((Join-Path $PSScriptRoot $name))
  $g.Dispose(); $bmp.Dispose()
  Write-Host "shot $name"
}
function Find-Button($root, [string]$needle) {
  $cond = New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::NameProperty, $needle)
  $els = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $cond)
  if ($els.Count -gt 0) { return $els.Item(0) }
  # fallback: any element whose name contains the needle
  $all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition)
  foreach ($e in $all) {
    if ($e.Current.Name -and $e.Current.Name.Contains($needle)) { return $e }
  }
  return $null
}
function Invoke-Button($root, [string]$needle, [string]$what) {
  $el = Find-Button $root $needle
  if (-not $el) { Write-Host "NOT FOUND: $what"; return $false }
  Write-Host "found $what : Name='$($el.Current.Name)' Type=$($el.Current.ControlType)"
  $pattern = $el.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
  $pattern.Invoke()
  Start-Sleep -Milliseconds 1200
  return $true
}

$p = Get-Process vid2txt -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $p) { Write-Error "no vid2txt process"; exit 1 }
$h = $p.MainWindowHandle
Write-Host "hwnd=$h pid=$($p.Id)"
$el = [System.Windows.Automation.AutomationElement]::FromHandle($h)
$el.SetFocus()
[Win32e]::ShowWindow($h, 9) | Out-Null
[Win32e]::MoveWindow($h, 1400, 500, 800, 830, $true) | Out-Null
Start-Sleep -Milliseconds 800
Shot "moved.png"

Invoke-Button $el "Settings" "gear"
Shot "settings.png"

Invoke-Button $el "Back" "back"
Shot "main2.png"

Write-Host "click-test5 done"
Get-Process vid2txt -ErrorAction SilentlyContinue | Select-Object Id, MainWindowTitle | Format-List
