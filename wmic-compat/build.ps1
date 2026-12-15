<#
.SYNOPSIS
  Build the WMIC compatibility shim (wmic.exe) from source.

.DESCRIPTION
  Uses the C# compiler that ships with the .NET Framework on Windows. No
  administrator rights and no NuGet/dotnet SDK are required.

.EXAMPLE
  .\wmic-compat\build.ps1
#>

[CmdletBinding()]
param(
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
if (-not $OutDir) { $OutDir = Join-Path $root 'dist' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$cscCandidates = @(
  (Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
  (Join-Path $env:SystemRoot 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
)
$csc = $cscCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) {
  throw 'csc.exe (.NET Framework 4.x) not found. Install .NET Framework 4.8 or build with the .NET SDK.'
}

$source = Join-Path $root 'src\wmic.cs'
$output = Join-Path $OutDir 'wmic.exe'
if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
  throw "Source file not found: $source"
}
Remove-Item -LiteralPath $output -Force -ErrorAction SilentlyContinue

& $csc /nologo /target:exe /platform:anycpu /optimize+ /r:System.dll /r:System.Core.dll /out:$output $source
if (-not (Test-Path -LiteralPath $output -PathType Leaf)) {
  throw "Compilation failed; output not created: $output"
}

Write-Host "Built: $output" -ForegroundColor Green
Write-Host 'Next: .\wmic-compat\install.ps1 -AddToUserPath'
