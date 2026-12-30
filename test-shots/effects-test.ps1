# Effects test: (1) GUI model download, (2) update check, (3) transcription
# with non-default settings end-to-end (outputs, keep_temp, overwrite).
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class DpiE { [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); }
public class Win32e {
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hgt, bool repaint);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint data, UIntPtr e);
}
"@
[DpiE]::SetProcessDpiAwareness(2) | Out-Null

$root = Split-Path $PSScriptRoot -Parent
$settingsPath = "$env:APPDATA\com.dsuriano.vid2txt\settings.json"
$historyPath = "$env:APPDATA\com.dsuriano.vid2txt\history.json"
$modelsDir = "$env:APPDATA\com.dsuriano.vid2txt\models"
$outDir = Join-Path $root "models-test\out-test"
New-Item -ItemType Directory -Force $outDir | Out-Null
Remove-Item "$outDir\*" -ErrorAction SilentlyContinue
$pass = 0; $fail = 0
function Check($label, $cond) {
  if ($cond) { Write-Host "  PASS $label"; $script:pass++ } else { Write-Host "  FAIL $label"; $script:fail++ }
}
function Get-Settings { if (-not (Test-Path $settingsPath)) { return $null }; return (Get-Content $settingsPath -Raw | ConvertFrom-Json) }
function Get-History { if (-not (Test-Path $historyPath)) { return @() }; return @(Get-Content $historyPath -Raw | ConvertFrom-Json) }
function Wait-Field($field, $expected, $label) {
  for ($i = 0; $i -lt 10; $i++) {
    $s = Get-Settings
    if ($s -and $s.$field -eq $expected) { Check "$label ($field=$expected)" $true; return $true }
    Start-Sleep -Milliseconds 300
  }
  Check "$label ($field expected $expected, got $(if ($s) { $s.$field } else { 'no file' }))" $false
  return $false
}

Stop-Process -Name vid2txt -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2
Start-Process (Join-Path $root "src-tauri\target\release\vid2txt.exe")
Start-Sleep -Seconds 5
$p = Get-Process vid2txt | Select-Object -First 1
$h = $p.MainWindowHandle
$el = [System.Windows.Automation.AutomationElement]::FromHandle($h)
[Win32e]::ShowWindow($h, 9) | Out-Null
[Win32e]::MoveWindow($h, 1400, 500, 800, 830, $true) | Out-Null
Start-Sleep -Milliseconds 800

function Find-El($name, $type) {
  $all = $el.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition)
  return $all | Where-Object { $_.Current.Name -eq $name -and $_.Current.ControlType -eq $type } | Select-Object -First 1
}
function Press-Select($name, $key) {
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
function Click-Button($name) {
  $b = Find-El $name ([System.Windows.Automation.ControlType]::Button)
  $b.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
  Start-Sleep -Milliseconds 800
}
# The Back button's accessible name carries a leading control character, so
# match by substring, then wait until the main view (gear button) is back.
function Click-Back {
  $all = $el.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition)
  $b = $all | Where-Object { $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Button -and $_.Current.Name -match 'Back' } | Select-Object -First 1
  if (-not $b) { Write-Host "  FAIL Back button not found"; $script:fail++; return $false }
  $b.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
  for ($i = 0; $i -lt 10; $i++) {
    $gear = $el.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
      (New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::NameProperty, "Settings")))
    if ($gear) { Start-Sleep -Milliseconds 500; return $true }
    Start-Sleep -Milliseconds 400
  }
  Write-Host "  FAIL main view not restored after Back"; $script:fail++
  return $false
}
function Open-Settings {
  $gear = $el.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
    (New-Object System.Windows.Automation.PropertyCondition(
      [System.Windows.Automation.AutomationElement]::NameProperty, "Settings")))
  $r = $gear.Current.BoundingRectangle
  [Win32e]::SetCursorPos([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2)) | Out-Null
  [Win32e]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 100
  [Win32e]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
  Start-Sleep -Seconds 3
}

Open-Settings

Write-Host "== GUI model download (Whisper Tiny) =="
$dl = $el.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition) |
  Where-Object { $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Button -and $_.Current.Name -eq "Download" } |
  Select-Object -First 1
$dl.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
$tinyPath = Join-Path $modelsDir "ggml-tiny.bin"
$ok = $false
for ($i = 0; $i -lt 60; $i++) {
  if ((Test-Path $tinyPath) -and (Get-Item $tinyPath).Length -gt 70000000) { $ok = $true; break }
  Start-Sleep -Seconds 3
}
Check "ggml-tiny.bin downloaded (>70 MB)" $ok
$dl2 = $el.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition) |
  Where-Object { $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Button -and $_.Current.Name -eq "Downloaded" }
Check "button now shows Downloaded for Tiny" ($dl2.Count -ge 2)  # base.en + tiny
$msgEls = $el.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition) |
  Where-Object { $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Text -and $_.Current.Name -like "*ready*" }
Check "status message 'tiny ready'" ($msgEls.Count -gt 0)

Write-Host "== update check =="
Click-Button "Check for updates now"
$updMsg = $null
for ($i = 0; $i -lt 20; $i++) {
  $texts = $el.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition) |
    Where-Object { $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Text -and $_.Current.Name -like "*Update*" }
  if ($texts.Count -gt 0) { $updMsg = $texts[0].Current.Name; break }
  Start-Sleep -Seconds 3
}
Check "update check produced a message: $updMsg" ($null -ne $updMsg)
Check "app alive after update check" ([bool](Get-Process vid2txt -ErrorAction SilentlyContinue))

Write-Host "== non-default settings =="
Set-Input "Threads" 2; Wait-Field "threads" 2 "threads=2"
Set-Input "Processors" 2; Wait-Field "processors" 2 "processors=2"
Press-Select "Language" "{UP}"; Wait-Field "language" "auto" "language=auto"
Toggle-Box "Prefer GPU (if the build supports it)"; Wait-Field "gpu" $false "gpu off"
Toggle-Box "Translate to English (Whisper only)"; Wait-Field "translate" $true "translate on"
Set-Input "Initial prompt" "JFK speech"
Start-Sleep -Milliseconds 500
Check "initial_prompt set" ((Get-Settings).initial_prompt -eq "JFK speech")
Toggle-Box ".txt"; Wait-Field "output_txt" $false "txt off"
Toggle-Box ".vtt"; Wait-Field "output_vtt" $false "vtt off"
Toggle-Box ".json"; Wait-Field "output_json" $true "json on"
Toggle-Box "Detailed JSON (timing offsets, requires .json)"; Wait-Field "word_timestamps" $true "word_timestamps on"
Toggle-Box "Overwrite existing outputs"; Wait-Field "overwrite" $true "overwrite on"
Toggle-Box "Keep temporary .wav files"; Wait-Field "keep_temp" $true "keep_temp on"
# Output folder via the native picker.
$ob = $el.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition) |
  Where-Object { $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Button -and $_.Current.Name -like "*Output folder*" } | Select-Object -First 1
$ob.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
Start-Sleep -Seconds 2
$uiaRoot = [System.Windows.Automation.AutomationElement]::RootElement
$dlg = $uiaRoot.FindAll([System.Windows.Automation.TreeScope]::Descendants,
  (New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::NameProperty, "Select Folder"))) |
  Where-Object { $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Window } | Select-Object -First 1
$inner = $dlg.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.PropertyCondition]::TrueCondition)
$fr = ($inner | Where-Object { $_.Current.Name -eq "Folder:" } | Select-Object -First 1).Current.BoundingRectangle
$sr = ($inner | Where-Object { $_.Current.Name -eq "Select Folder" -and $_.Current.ControlType -ne [System.Windows.Automation.ControlType]::Window } | Select-Object -First 1).Current.BoundingRectangle
[Win32e]::SetCursorPos([int]($fr.X + $fr.Width + 300), [int]($fr.Y + $fr.Height / 2)) | Out-Null; Start-Sleep -Milliseconds 300
[Win32e]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 100
[Win32e]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 400
[System.Windows.Forms.SendKeys]::SendWait($outDir); Start-Sleep -Milliseconds 500
[Win32e]::SetCursorPos([int]($sr.X + $sr.Width / 2), [int]($sr.Y + $sr.Height / 2)) | Out-Null; Start-Sleep -Milliseconds 300
[Win32e]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 100
[Win32e]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Seconds 2
Wait-Field "output_dir" $outDir "output_dir=$outDir"

Click-Back

function Drag-File($name, $dstX, $dstY) {
  # Never drag while Settings is open: go Back first.
  $gear = $el.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
    (New-Object System.Windows.Automation.PropertyCondition(
      [System.Windows.Automation.AutomationElement]::NameProperty, "Settings")))
  if (-not $gear) { Click-Back }
  Start-Process explorer.exe -ArgumentList "/select,`"$root\models-test\$name`""
  Start-Sleep -Seconds 3
  # Find the window that actually contains the file, and move it aside so
  # it can't cover the vid2txt drop target.
  $wins = [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
    [System.Windows.Automation.TreeScope]::Children,
    (New-Object System.Windows.Automation.PropertyCondition(
      [System.Windows.Automation.AutomationElement]::ClassNameProperty, "CabinetWClass")))
  $exp = $null; $item = $null
  for ($wi = 0; $wi -lt $wins.Count; $wi++) {
    $cand = $wins.Item($wi).FindFirst([System.Windows.Automation.TreeScope]::Descendants,
      (New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::NameProperty, $name)))
    if ($cand) { $exp = $wins.Item($wi); $item = $cand; break }
  }
  if (-not $item) { Write-Host "FAIL: $name not found in Explorer"; return }
  [Win32e]::MoveWindow($exp.Current.NativeWindowHandle, 0, 0, 1300, 1000, $true) | Out-Null
  Start-Sleep -Milliseconds 500
  $r = $item.Current.BoundingRectangle
  $sx = [int]($r.X + 40); $sy = [int]($r.Y + $r.Height / 2)
  [Win32e]::SetCursorPos($sx, $sy) | Out-Null; Start-Sleep -Milliseconds 300
  [Win32e]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 500
  [Win32e]::SetCursorPos($sx + 15, $sy + 10) | Out-Null; Start-Sleep -Milliseconds 400
  for ($i = 1; $i -le 12; $i++) {
    [Win32e]::SetCursorPos([int]($sx + ($dstX - $sx) * $i / 12), [int]($sy + ($dstY - $sy) * $i / 12)) | Out-Null
    Start-Sleep -Milliseconds 120
  }
  Start-Sleep -Milliseconds 400
  [Win32e]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
}

Write-Host "== transcribe with non-default settings =="
Drag-File "jfk.mp4" 1800 915
Start-Sleep -Seconds 30
Check "jfk.srt in output_dir" (Test-Path (Join-Path $outDir "jfk.srt"))
Check "jfk.json in output_dir" (Test-Path (Join-Path $outDir "jfk.json"))
Check "jfk.txt absent (txt off)" (-not (Test-Path (Join-Path $outDir "jfk.txt")))
Check "jfk.vtt absent (vtt off)" (-not (Test-Path (Join-Path $outDir "jfk.vtt")))
$tempWavs = Get-ChildItem "$env:TEMP\vid2txt\jfk-*.wav" -ErrorAction SilentlyContinue
Check "temp wav kept (keep_temp)" ($tempWavs.Count -gt 0)
$hst = Get-History
Check "history: done, base.en, auto" ($hst.Count -gt 0 -and $hst[0].status -eq "done" -and $hst[0].model_id -eq "base.en" -and $hst[0].language -eq "auto")
if (Test-Path (Join-Path $outDir "jfk.json")) {
  $j = Get-Content (Join-Path $outDir "jfk.json") -Raw | ConvertFrom-Json
  Check "json has offsets (-ojf)" ($null -ne $j.transcription -and $null -ne $j.transcription[0].offsets)
  $allText = ($j.transcription | ForEach-Object { $_.text }) -join " "
  Check "transcript correct" ($allText -match "your country can do for you" -and $allText -match "ask")
}

Write-Host "== overwrite off blocks second run =="
Open-Settings
Toggle-Box "Overwrite existing outputs"; Wait-Field "overwrite" $false "overwrite off"
Click-Back
Drag-File "jfk.mp4" 1800 915
Start-Sleep -Seconds 15
$hst = Get-History
Check "history: second run errored (output exists)" ($hst.Count -gt 0 -and $hst[0].status -eq "error")

Write-Host "== keep_temp off cleans up =="
Open-Settings
Toggle-Box "Keep temporary .wav files"; Wait-Field "keep_temp" $false "keep_temp off"
Toggle-Box "Overwrite existing outputs"; Wait-Field "overwrite" $true "overwrite on"
Click-Back
Drag-File "jfk.mp4" 1800 915
Start-Sleep -Seconds 30
$tempWavs = Get-ChildItem "$env:TEMP\vid2txt\jfk-*.wav" -ErrorAction SilentlyContinue
Check "temp wav removed (keep_temp off)" ($tempWavs.Count -eq 0)
$hst = Get-History
Check "history: done again" ($hst.Count -gt 0 -and $hst[0].status -eq "done")

Write-Host "effects-test done: $pass passed, $fail failed"
