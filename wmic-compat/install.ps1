<#
.SYNOPSIS
  Install the WMIC compatibility shim for the current user.

.DESCRIPTION
  Copies dist\wmic.exe into a per-user directory. With -AddToUserPath the
  directory is also appended to the user PATH registry value. No administrator
  rights are required and the system PATH is never modified.

  Because Windows resolves bare executable names through PATH, the shim only
  affects processes started after the PATH change is visible to them. Restart
  Arduino IDE (and possibly explorer.exe / sign out and back in) after adding
  it to PATH. If a real wmic.exe is installed later, System32 wins.

.PARAMETER AddToUserPath
  Persist the shim directory in the current user's PATH.

.PARAMETER Uninstall
  Remove the shim directory and its user PATH entry.

.EXAMPLE
  .\wmic-compat\build.ps1
  .\wmic-compat\install.ps1 -AddToUserPath
#>

[CmdletBinding()]
param(
  [switch]$AddToUserPath,
  [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$compatDir = Join-Path $env:LOCALAPPDATA 'ArduinoLibUpdater\wmic-compat'
$exePath = Join-Path $compatDir 'wmic.exe'
$root = $PSScriptRoot

function Get-UserPathParts {
  $value = [Environment]::GetEnvironmentVariable('Path', 'User')
  if (-not $value) { return @() }
  return @($value -split ';' | Where-Object { $_ -and $_.Trim() } | ForEach-Object { $_.Trim() })
}

function Set-UserPathParts {
  param([string[]]$Parts)
  $joined = ($Parts -join ';')
  [Environment]::SetEnvironmentVariable('Path', $joined, 'User')
}

$parts = Get-UserPathParts
$hasEntry = $false
foreach ($part in $parts) {
  if ($part.TrimEnd('\') -ieq $compatDir.TrimEnd('\')) { $hasEntry = $true; break }
}

if ($Uninstall) {
  if ($hasEntry) {
    $newParts = @($parts | Where-Object { $_.TrimEnd('\') -ine $compatDir.TrimEnd('\') })
    Set-UserPathParts $newParts
    Write-Host 'Removed shim directory from the user PATH.' -ForegroundColor Green
  }
  if (Test-Path -LiteralPath $compatDir) {
    Remove-Item -LiteralPath $compatDir -Recurse -Force
    Write-Host "Removed: $compatDir" -ForegroundColor Green
  }
  Write-Host 'Restart Arduino IDE / explorer.exe to make the change visible to new processes.'
  return
}

if (-not (Test-Path -LiteralPath $exePath -PathType Leaf)) {
  $built = Join-Path $root 'dist\wmic.exe'
  if (Test-Path -LiteralPath $built -PathType Leaf) {
    New-Item -ItemType Directory -Force -Path $compatDir | Out-Null
    Copy-Item -LiteralPath $built -Destination $exePath -Force
  } else {
    throw "Shim not found. Run wmic-compat\build.ps1 first (looked for $built)."
  }
}

Write-Host "Installed: $exePath"

if ($AddToUserPath) {
  if (-not $hasEntry) {
    $newParts = @($parts + $compatDir)
    Set-UserPathParts $newParts
    Write-Host 'Added the shim directory to the current user PATH.' -ForegroundColor Green
  } else {
    Write-Host 'User PATH already contains the shim directory.'
  }
  Write-Host ''
  Write-Host 'Restart Arduino IDE. If it still does not pick it up, restart explorer.exe or sign out/in.' -ForegroundColor Yellow
} else {
  Write-Host ''
  Write-Host 'The shim is installed but not on PATH yet. Either:'
  Write-Host "  - run this script again with -AddToUserPath, or"
  Write-Host "  - add this directory to PATH manually: $compatDir"
  Write-Host ''
  Write-Host 'Verify with: wmic process get ParentProcessId'
}
