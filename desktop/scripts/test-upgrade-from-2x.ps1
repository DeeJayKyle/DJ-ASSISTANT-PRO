# Windows CI: the v3 installer updates DJ Assistant 2.x in place.
#  1. install DJ Assistant 2.7.0 as a DJ has it, with a library (2.x data);
#  2. update exactly as 2.x's auto-updater does (installer /P /UPDATE);
#  3. same folder, registration, program name and shortcuts; 2.x files gone;
#  4. first start brings the 2.x library over (report written, verified) and
#     the 2.x data is byte-for-byte unchanged;
#  5. the normal interactive-style path (silent install over 2.x) works too;
#  6. uninstalling keeps the DJ's data.
param(
  [Parameter(Mandatory)] [string] $Setup,
  [Parameter(Mandatory)] [string] $Version,
  [Parameter(Mandatory)] [string] $Seed   # seed_2x example binary
)
$ErrorActionPreference = 'Stop'
$Setup = [IO.Path]::GetFullPath($Setup)
$dir = Join-Path $env:LOCALAPPDATA 'DJ Assistant'
$data = Join-Path $env:APPDATA 'com.deejaykyle.djassistant'
$v3 = Join-Path $data 'v3'
$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\DJ Assistant'
$menu = Join-Path ([Environment]::GetFolderPath('Programs')) 'DJ Assistant.lnk'
function Check($ok, $what) { if (-not $ok) { throw "FAILED: $what" } ; Write-Host "ok - $what" }
function Run($exe, $argList) {
  $p = Start-Process $exe -ArgumentList $argList -Wait -PassThru
  if ($p.ExitCode -ne 0) { throw "$exe $argList exited with $($p.ExitCode)" }
}
function Target($lnk) { (New-Object -ComObject WScript.Shell).CreateShortcut($lnk).TargetPath }
function Hashes { Get-ChildItem $data -File -Recurse | Where-Object { $_.FullName -notlike "$v3*" } | Sort-Object FullName | ForEach-Object { "$($_.FullName)=$((Get-FileHash $_.FullName).Hash)" } }
function Smoke($seconds) {
  $p = Start-Process (Join-Path $dir 'dj_assistant.exe') -PassThru
  Start-Sleep -Seconds $seconds
  $alive = -not $p.HasExited
  $code = if ($alive) { 0 } else { $p.ExitCode }
  if ($alive) { Stop-Process -Id $p.Id -Force; Start-Sleep -Seconds 2 }
  Check $alive "the app starts and keeps running (exit code $code)"
}
function Install2x {
  $old = Join-Path $env:RUNNER_TEMP 'DJ-Assistant_2.7.0_x64-setup.exe'
  if (-not (Test-Path $old)) {
    Invoke-WebRequest 'https://github.com/DeeJayKyle/DJ-ASSISTANT-PRO/releases/download/v2.7.0/DJ-Assistant_2.7.0_x64-setup.exe' -OutFile $old
  }
  Run $old '/S'
  Check ((Get-ItemProperty $key).DisplayVersion -eq '2.7.0') '2.7.0 is installed'
  Check (Test-Path (Join-Path $dir 'flutter_windows.dll')) '2.7.0 program files are in place'
}

# 1. DJ Assistant 2.7.0 with a library
Install2x
if (-not (Test-Path $menu)) { New-Item -ItemType Directory -Force (Split-Path $menu) | Out-Null; (New-Object -ComObject WScript.Shell).CreateShortcut($menu) | ForEach-Object { $_.TargetPath = (Join-Path $dir 'dj_assistant.exe'); $_.Save() } }
& $Seed $data
if ($LASTEXITCODE -ne 0) { throw "seeding the 2.x library failed" }
Set-Content (Join-Path $data 'keep-me.txt') 'the DJ library'
$before = Hashes

# 2. the 2.x auto-update path
Run $Setup '/P /UPDATE'
$reg = Get-ItemProperty $key
Check ($reg.DisplayVersion -eq $Version) "registered as $Version"
Check ($reg.MainBinaryName -eq 'dj_assistant.exe') 'registered program is still dj_assistant.exe'

# 3. same place, 2.x program files gone
Check (Test-Path (Join-Path $dir 'dj_assistant.exe')) 'new program installed in the same folder'
Check (-not (Test-Path (Join-Path $dir 'flutter_windows.dll'))) '2.x Flutter engine removed'
Check (-not (Test-Path (Join-Path $dir 'data'))) '2.x assets folder removed'
Check (Test-Path (Join-Path $dir 'worker\djworker\djworker.exe')) 'analysis worker installed'
Check (Test-Path (Join-Path $dir 'ffmpeg\ffmpeg.exe')) 'FFmpeg installed'
Check ((Target $menu) -eq (Join-Path $dir 'dj_assistant.exe')) 'Start menu shortcut opens the new version'
Check (Test-Path (Join-Path $data 'keep-me.txt')) 'app data kept'

# 4. first start takes over the 2.x library
Smoke 30
$marker = Join-Path $v3 'upgraded-from-2x.json'
Check (Test-Path $marker) 'first start brought the 2.x library over'
$r = Get-Content $marker -Raw | ConvertFrom-Json
Write-Host ($r | ConvertTo-Json -Depth 5)
Check ($r.ok -eq $true) 'every 2.x account came over and verified'
Check ($r.accounts[0].name -eq 'My library') 'account keeps its 2.x name'
Check ($r.accounts[0].tracks -ge 1) 'tracks came over'
Check (Test-Path (Join-Path $v3 'catalogue.sqlite3')) 'the library is the main account (no extra account)'
$after = Hashes
Check ((Compare-Object $before $after) -eq $null) '2.x data is byte-for-byte unchanged'
Smoke 15  # a second start: no second import
Check ((Get-ChildItem (Join-Path $v3 'accounts') -Directory -ErrorAction SilentlyContinue | Measure-Object).Count -eq 0) 'no duplicate account on the next start'

# 5. the installer run by hand (silent) over 2.x
Run (Join-Path $dir 'uninstall.exe') "/S _?=$dir"
Remove-Item (Join-Path $dir 'uninstall.exe') -ErrorAction SilentlyContinue
Check (Test-Path (Join-Path $data 'keep-me.txt')) 'uninstall keeps the app data'
Check (Test-Path $marker) 'uninstall keeps the v3 library'
Install2x
Run $Setup '/S'
Check ((Get-ItemProperty $key).DisplayVersion -eq $Version) "silent install over 2.7.0 registers $Version"
Check (-not (Test-Path (Join-Path $dir 'flutter_windows.dll'))) '2.x program files gone after a normal install'
Check (Test-Path $menu) 'Start menu shortcut present'
Smoke 15
Check ((Compare-Object $before (Hashes)) -eq $null) '2.x data still unchanged'
Write-Host 'Upgrade checks passed.'
