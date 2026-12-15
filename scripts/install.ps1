<#
.SYNOPSIS
  Install the Arduino Lib Updater plugin into the current user's Arduino IDE.

.DESCRIPTION
  Arduino IDE 2.x keeps user plugins in %USERPROFILE%\.arduinoIDE\plugins and
  deploys them to %USERPROFILE%\.arduinoIDE\deployedPlugins. This script copies
  the built .vsix and unpacks it into the deployment directory as well, so the
  IDE can load it even if automatic unpacking is skipped.

  No administrator rights are required. Restart Arduino IDE afterwards.

.EXAMPLE
  .\scripts\install.ps1
  .\scripts\install.ps1 -VsixPath .\arduino-lib-updater-1.0.0.vsix
#>

[CmdletBinding()]
param(
  [string]$VsixPath = ''
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent

if (-not $VsixPath) {
  $pkgJson = [System.IO.File]::ReadAllText((Join-Path $repo 'package.json'), [System.Text.Encoding]::UTF8)
  $pkg = $pkgJson | ConvertFrom-Json
  $VsixPath = Join-Path $repo ("{0}-{1}.vsix" -f $pkg.name, $pkg.version)
}
if (-not (Test-Path -LiteralPath $VsixPath -PathType Leaf)) {
  throw "VSIX not found: $VsixPath. Run scripts\package.ps1 first."
}
$VsixPath = (Resolve-Path -LiteralPath $VsixPath).Path

$pluginsDir = Join-Path $env:USERPROFILE '.arduinoIDE\plugins'
$deployedDir = Join-Path $env:USERPROFILE '.arduinoIDE\deployedPlugins'
New-Item -ItemType Directory -Force -Path $pluginsDir, $deployedDir | Out-Null

$vsixName = Split-Path -Leaf $VsixPath
$deployName = [System.IO.Path]::GetFileNameWithoutExtension($VsixPath)
$deployPath = Join-Path $deployedDir $deployName

Copy-Item -LiteralPath $VsixPath -Destination (Join-Path $pluginsDir $vsixName) -Force
if (Test-Path -LiteralPath $deployPath) {
  Remove-Item -LiteralPath $deployPath -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $deployPath | Out-Null
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::ExtractToDirectory($VsixPath, $deployPath)

foreach ($rel in @('extension.vsixmanifest', '[Content_Types].xml', 'extension\package.json', 'extension\out\extension.js', 'extension\resources\update-libs.ps1')) {
  if (-not (Test-Path -LiteralPath (Join-Path $deployPath $rel))) {
    throw "Deployment is incomplete, missing: $rel"
  }
}

Write-Host "VSIX copied to: $pluginsDir\$vsixName"
Write-Host "Unpacked to:    $deployPath"
Write-Host 'Restart Arduino IDE to load the plugin.' -ForegroundColor Green
Write-Host ''
Write-Host 'Optional: if Arduino IDE logs "spawn wmic.exe ENOENT" while closing, see wmic-compat\README.md.'
