# Settings test: change every user-facing setting via UIA, verify settings.json
# on disk after each change, then verify persistence across a restart.
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class DpiS { [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); }
public class Win32s {
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hgt, bool repaint);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint data, UIntPtr e);
}
"@
[DpiS]::SetProcessDpiAwareness(2) | Out-Null

$root = Split-Path $PSScriptRoot -Parent
$settingsPath = "$env:APPDATA\com.dsuriano.vid2txt\settings.json"
$pass = 0; $fail = 0
function Check($label, $cond) {
  if ($cond) { Write-Host "  PASS $label"; $script:pass++ } else { Write-Host "  FAIL $label"; $script:fail++ }
}
function Get-Settings {
  if (-not (Test-Path $settingsPath)) { return $null }
  return (Get-Content $settingsPath -Raw | ConvertFrom-Json)
}
function Wait-Field($field, $expected, $label) {
  for ($i = 0; $i -lt 10; $i++) {
    $s = Get-Settings
    if ($s -and $s.$field -eq $expected) { Check "$label ($field=$expected)" $true; return $true }
    Start-Sleep -Milliseconds 300
  }
  Check "$label ($field expected $expected, got $(if ($s) { $s.$field } else { 'no file' }))" $false
  return $false
}

# Clean start: kill any running instance so state is known.
Stop-Process -Name vid2txt -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2
Start-Process (Join-Path $root "src-tauri\target\release\vid2txt.exe")
Start-Sleep -Seconds 5
$p = Get-Process vid2txt | Select-Object -First 1
$h = $p.MainWindowHandle
$el = [System.Windows.Automation.AutomationElement]::FromHandle($h)
[Win32s]::ShowWindow($h, 9) | Out-Null
[Win32s]::MoveWindow($h, 1400, 500, 800, 830, $true) | Out-Null
Start-Sleep -Milliseconds 800

# Open Settings by clicking the gear button.
$gear = $el.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
  (New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::NameProperty, "Settings")))
$r = $gear.Current.BoundingRectangle
[Win32s]::SetCursorPos([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2)) | Out-Null
[Win32s]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 100
[Win32s]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Seconds 3

function Find-El($name, $type) {
  $all = $el.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition)
  return $all | Where-Object { $_.Current.Name -eq $name -and $_.Current.ControlType -eq $type } | Select-Object -First 1
}
function Press-Select($name, $key) {
  # Wait until the change lands in settings.json (keystrokes can lag).
  $field = if ($name -eq "Engine") { "engine" } elseif ($name -eq "Model") { "model_id" } else { "language" }
  $before = (Get-Settings).$field
  for ($try = 0; $try -lt 3; $try++) {
    $cb = Find-El $name ([System.Windows.Automation.ControlType]::ComboBox)
    $cb.SetFocus(); Start-Sleep -Milliseconds 400
    [System.Windows.Forms.SendKeys]::SendWait($key)
    for ($j = 0; $j -lt 10; $j++) {
      Start-Sleep -Milliseconds 300
      if ((Get-Settings).$field -ne $before) { return }
    }
  }
}
function Toggle-Box($name) {
  $cb = Find-El $name ([System.Windows.Automation.ControlType]::CheckBox)
  $cb.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Toggle()
  Start-Sleep -Milliseconds 600
}
function Set-Input($name, $value) {
  $e = Find-El $name ([System.Windows.Automation.ControlType]::Spinner)
  if (-not $e) { $e = Find-El $name ([System.Windows.Automation.ControlType]::Edit) }
  try { $e.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue([string]$value) }
  catch { $e.SetFocus(); [System.Windows.Forms.SendKeys]::SendWait("^a"); [System.Windows.Forms.SendKeys]::SendWait([string]$value) }
  Start-Sleep -Milliseconds 600
}

Write-Host "== engine cycle (model auto-reset) =="
# Normalize to whisper first (previous runs may have left another engine).
for ($i = 0; $i -lt 3; $i++) { $s0 = Get-Settings; if ($s0 -and $s0.engine -eq "whisper") { break }; Press-Select "Engine" "{UP}" }
Press-Select "Engine" "{DOWN}"; Wait-Field "engine" "parakeet" "engine->parakeet"; Wait-Field "model_id" "parakeet-tdt-0.6b-v2" "model auto-reset to parakeet"
Press-Select "Engine" "{DOWN}"; Wait-Field "engine" "canary" "engine->canary"; Wait-Field "model_id" "canary-1b-v2" "model auto-reset to canary"
Press-Select "Engine" "{UP}"; Wait-Field "engine" "parakeet" "engine->parakeet (up)"
Press-Select "Engine" "{UP}"; Wait-Field "engine" "whisper" "engine->whisper (up)"; Wait-Field "model_id" "tiny" "model auto-reset to first whisper model"

Write-Host "== model cycle (all 16 whisper models) =="
$seen = @((Get-Settings).model_id)
for ($i = 0; $i -lt 20 -and $seen[-1] -ne "large-v3-turbo-q5_0"; $i++) {
  Press-Select "Model" "{DOWN}"
  $seen += (Get-Settings).model_id
}
Write-Host "  models seen: $($seen -join ', ')"
Check "16 unique whisper models selectable" ($seen.Count -eq 16 -and ($seen | Select-Object -Unique).Count -eq 16)
Check "last model is large-v3-turbo-q5_0" ($seen[-1] -eq "large-v3-turbo-q5_0")
for ($i = 0; $i -lt 20 -and (Get-Settings).model_id -ne "tiny"; $i++) {
  Press-Select "Model" "{UP}"
}
Wait-Field "model_id" "tiny" "back to tiny"

Write-Host "== language cycle =="
for ($i = 0; $i -lt 100; $i++) { Press-Select "Language" "{UP}" }
Wait-Field "language" "auto" "language->auto (top)"
Press-Select "Language" "{DOWN}"; Wait-Field "language" "en" "language->en"
Press-Select "Language" "{DOWN}"; Wait-Field "language" "es" "language->es"
Press-Select "Language" "{DOWN}"; Wait-Field "language" "fr" "language->fr"
Press-Select "Language" "{DOWN}"; Wait-Field "language" "de" "language->de"
for ($i = 0; $i -lt 94; $i++) { Press-Select "Language" "{DOWN}" }
Wait-Field "language" "yue" "language->yue (last, 98 downs from auto)"
for ($i = 0; $i -lt 98; $i++) { Press-Select "Language" "{UP}" }
Wait-Field "language" "auto" "language back to auto"

Write-Host "== numbers =="
Set-Input "Threads" 1; Wait-Field "threads" 1 "threads=1"
Set-Input "Threads" 8; Wait-Field "threads" 8 "threads=8"
Set-Input "Threads" 32; Wait-Field "threads" 32 "threads=32"
Set-Input "Processors" 2; Wait-Field "processors" 2 "processors=2"
Set-Input "Processors" 8; Wait-Field "processors" 8 "processors=8"
Set-Input "Processors" 1; Wait-Field "processors" 1 "processors back to 1"

Write-Host "== checkboxes =="
Toggle-Box "Prefer GPU (if the build supports it)"; Wait-Field "gpu" $false "gpu off"
Toggle-Box "Prefer GPU (if the build supports it)"; Wait-Field "gpu" $true "gpu on"
Toggle-Box "Translate to English (Whisper only)"; Wait-Field "translate" $true "translate on"
Toggle-Box "Translate to English (Whisper only)"; Wait-Field "translate" $false "translate off"
Toggle-Box ".txt"; Wait-Field "output_txt" $false "txt off"
Toggle-Box ".txt"; Wait-Field "output_txt" $true "txt on"
Toggle-Box ".vtt"; Wait-Field "output_vtt" $false "vtt off"
Toggle-Box ".vtt"; Wait-Field "output_vtt" $true "vtt on"
Toggle-Box ".srt"; Wait-Field "output_srt" $false "srt off"
Toggle-Box ".srt"; Wait-Field "output_srt" $true "srt on"
Toggle-Box ".json"; Wait-Field "output_json" $true "json on"
Toggle-Box ".json"; Wait-Field "output_json" $false "json off"
Toggle-Box "Detailed JSON (timing offsets, requires .json)"; Wait-Field "word_timestamps" $true "word_timestamps on"
Toggle-Box "Detailed JSON (timing offsets, requires .json)"; Wait-Field "word_timestamps" $false "word_timestamps off"
Toggle-Box "Overwrite existing outputs"; Wait-Field "overwrite" $true "overwrite on"
Toggle-Box "Overwrite existing outputs"; Wait-Field "overwrite" $false "overwrite off"
Toggle-Box "Keep temporary .wav files"; Wait-Field "keep_temp" $true "keep_temp on"
Toggle-Box "Keep temporary .wav files"; Wait-Field "keep_temp" $false "keep_temp off"
Toggle-Box "Check for updates on launch"; Wait-Field "auto_update" $false "auto_update off"
Toggle-Box "Check for updates on launch"; Wait-Field "auto_update" $true "auto_update on"

Write-Host "== initial prompt =="
Set-Input "Initial prompt" "test prompt 123"
Start-Sleep -Milliseconds 800
Check "initial_prompt saved" ((Get-Settings).initial_prompt -eq "test prompt 123")
Set-Input "Initial prompt" ""
Start-Sleep -Milliseconds 800
Check "initial_prompt cleared" ((Get-Settings).initial_prompt -eq "")

New-Item -ItemType Directory -Force (Join-Path $root "models-test\out-test") | Out-Null
Write-Host "== output folder =="
$btns = $el.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition)
$ob = $btns | Where-Object { $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Button -and $_.Current.Name -like "*Output folder*" } | Select-Object -First 1
if ($ob) {
  $ob.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
  Start-Sleep -Seconds 2
  # Click inside the Folder: box (its rect is physical, DPI awareness is on),
  # type the path, then click the Select Folder button.
  $uiaRoot = [System.Windows.Automation.AutomationElement]::RootElement
  $dlg = $uiaRoot.FindAll([System.Windows.Automation.TreeScope]::Descendants,
    (New-Object System.Windows.Automation.PropertyCondition(
      [System.Windows.Automation.AutomationElement]::NameProperty, "Select Folder"))) |
    Where-Object { $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Window } | Select-Object -First 1
  $inner = $dlg.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition)
  $fr = ($inner | Where-Object { $_.Current.Name -eq "Folder:" } | Select-Object -First 1).Current.BoundingRectangle
  $sr = ($inner | Where-Object { $_.Current.Name -eq "Select Folder" -and $_.Current.ControlType -ne [System.Windows.Automation.ControlType]::Window } | Select-Object -First 1).Current.BoundingRectangle
  Write-Host "  folder box rect=$fr select rect=$sr"
  [Win32s]::SetCursorPos([int]($fr.X + $fr.Width + 300), [int]($fr.Y + $fr.Height / 2)) | Out-Null; Start-Sleep -Milliseconds 300
  [Win32s]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 100
  [Win32s]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
  Start-Sleep -Milliseconds 400
  [System.Windows.Forms.SendKeys]::SendWait("C:\Users\david\vid2txt-tauri\models-test\out-test"); Start-Sleep -Milliseconds 500
  [Win32s]::SetCursorPos([int]($sr.X + $sr.Width / 2), [int]($sr.Y + $sr.Height / 2)) | Out-Null; Start-Sleep -Milliseconds 300
  [Win32s]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 100
  [Win32s]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
  Start-Sleep -Seconds 2
  Wait-Field "output_dir" "C:\Users\david\vid2txt-tauri\models-test\out-test" "output_dir set via folder picker"
  # Reset
  $btns2 = $el.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition)
  $reset = $btns2 | Where-Object { $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Button -and $_.Current.Name -eq "Reset" } | Select-Object -First 1
  if ($reset) { $reset.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke(); Start-Sleep -Milliseconds 800 }
  Check "output_dir reset to null" ((Get-Settings).output_dir -eq $null)
} else { Check "output folder button found" $false }

Write-Host "== translate disabled for NVIDIA =="
Press-Select "Engine" "{DOWN}"  # -> parakeet
Start-Sleep -Milliseconds 800
$tr = Find-El "Translate to English (Whisper only)" ([System.Windows.Automation.ControlType]::CheckBox)
Check "translate disabled on parakeet" ($tr.Current.IsEnabled -eq $false)
Press-Select "Engine" "{UP}"  # -> whisper

Write-Host "== persistence across restart =="
Set-Input "Threads" 8; Wait-Field "threads" 8 "threads=8 before restart"
Stop-Process -Name vid2txt -Force; Start-Sleep -Seconds 3
Start-Process (Join-Path $root "src-tauri\target\release\vid2txt.exe")
Start-Sleep -Seconds 5
$p2 = Get-Process vid2txt -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $p2) { Start-Process (Join-Path $root "src-tauri\target\release\vid2txt.exe"); Start-Sleep -Seconds 5; $p2 = Get-Process vid2txt | Select-Object -First 1 }
$el = [System.Windows.Automation.AutomationElement]::FromHandle($p2.MainWindowHandle)
[Win32s]::ShowWindow($p2.MainWindowHandle, 9) | Out-Null
[Win32s]::MoveWindow($p2.MainWindowHandle, 1400, 500, 800, 830, $true) | Out-Null
Start-Sleep -Milliseconds 800
$el2 = $el
$gear2 = $el.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
  (New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::NameProperty, "Settings")))
$rr = $gear2.Current.BoundingRectangle
[Win32s]::SetCursorPos([int]($rr.X + $rr.Width / 2), [int]($rr.Y + $rr.Height / 2)) | Out-Null
[Win32s]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 100
[Win32s]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Seconds 3
# Spinner ValuePattern reads empty in WebView2, so verify via disk + UI presence.
$th = $el2.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition) |
  Where-Object { $_.Current.Name -eq "Threads" -and $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Spinner } | Select-Object -First 1
Check "threads=8 survived restart (settings.json)" ((Get-Settings).threads -eq 8 -and $null -ne $th)

# Restore defaults for the next test run.
Set-Input "Threads" 4
Write-Host "settings-test done: $pass passed, $fail failed"
