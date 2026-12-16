<#
.SYNOPSIS
  Downloads a verified Windows x64 ffmpeg.exe into
  dj_assistant_flutter/assets/bin/ffmpeg.exe (used by developers and CI).

.DESCRIPTION
  Fetches the LGPL "essentials"-style static build from BtbN/FFmpeg-Builds
  (GitHub releases), verifies the ZIP's SHA-256 against the release's
  checksums.sha256 — or against -Sha256 when you pin one — extracts
  bin/ffmpeg.exe and its LICENSE, and checks the binary can encode Opus and
  MP3 (what DJ Assistant needs for its 25-second snippets).

  The LGPL build is used (not GPL) so the app can bundle it; its source is
  published by FFmpeg and BtbN/FFmpeg-Builds.

.PARAMETER Branch
  FFmpeg release branch to fetch: n8.1 (default) or n9.1.

.PARAMETER Sha256
  Optional expected SHA-256 of the ZIP. When given, the release's checksum
  file is not trusted on its own.

.PARAMETER Force
  Download again even when ffmpeg.exe is already there.
#>
param(
  [ValidateSet('n8.1', 'n9.1')]
  [string]$Branch = 'n8.1',
  [string]$Sha256 = '',
  [string]$Dest = '',
  [switch]$Force
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$root = Split-Path -Parent $PSScriptRoot
if (-not $Dest) {
  $Dest = Join-Path $root 'dj_assistant_flutter/assets/bin/ffmpeg.exe'
}
$binDir = Split-Path -Parent $Dest
New-Item -ItemType Directory -Force -Path $binDir | Out-Null

if ((Test-Path $Dest) -and -not $Force) {
  Write-Host "ffmpeg.exe already present at $Dest (use -Force to replace)."
  exit 0
}

$ver = $Branch.TrimStart('n')
$zipName = "ffmpeg-$Branch-latest-win64-lgpl-$ver.zip"
$base = 'https://github.com/BtbN/FFmpeg-Builds/releases/download/latest'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("dja-ffmpeg-" + [Guid]::NewGuid())
New-Item -ItemType Directory -Path $tmp | Out-Null

try {
  $zip = Join-Path $tmp $zipName
  Write-Host "Downloading $zipName…"
  Invoke-WebRequest -Uri "$base/$zipName" -OutFile $zip -UseBasicParsing

  $expected = $Sha256.Trim().ToLowerInvariant()
  if (-not $expected) {
    $sums = (Invoke-WebRequest -Uri "$base/checksums.sha256" -UseBasicParsing).Content
    if ($sums -is [byte[]]) { $sums = [Text.Encoding]::UTF8.GetString($sums) }
    $line = ($sums -split "`n") | Where-Object { $_ -match "\s\*?$([regex]::Escape($zipName))\s*$" } | Select-Object -First 1
    if (-not $line) { throw "No checksum listed for $zipName" }
    $expected = ($line -split '\s+')[0].ToLowerInvariant()
  }
  $actual = (Get-FileHash -Algorithm SHA256 -Path $zip).Hash.ToLowerInvariant()
  if ($actual -ne $expected) {
    throw "SHA-256 mismatch for ${zipName}: expected $expected, got $actual"
  }
  Write-Host "SHA-256 verified: $actual"

  Expand-Archive -Path $zip -DestinationPath $tmp -Force
  $exe = Get-ChildItem -Path $tmp -Recurse -Filter 'ffmpeg.exe' | Select-Object -First 1
  if (-not $exe) { throw 'ffmpeg.exe not found in the archive' }
  Copy-Item $exe.FullName $Dest -Force
  $license = Get-ChildItem -Path $tmp -Recurse -Filter 'LICENSE.txt' | Select-Object -First 1
  if ($license) {
    Copy-Item $license.FullName (Join-Path $binDir 'FFMPEG-LICENSE.txt') -Force
  }

  # The snippet slicer needs these two encoders.
  $encoders = & $Dest -hide_banner -encoders 2>$null | Out-String
  foreach ($enc in 'libopus', 'libmp3lame') {
    if ($encoders -notmatch $enc) { throw "this ffmpeg cannot encode with $enc" }
  }
  $first = (& $Dest -hide_banner -version | Select-Object -First 1)
  Write-Host "Installed $first"
  Write-Host "  -> $Dest"
}
finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
