<#
.SYNOPSIS
  Compile and package the Arduino Lib Updater plugin as a .vsix file.

.DESCRIPTION
  Does not depend on @vscode/vsce. A .vsix is just a zip with:
    extension.vsixmanifest
    [Content_Types].xml
    extension/... (package.json, out/, resources/, README.md, LICENSE)

.EXAMPLE
  .\scripts\package.ps1
  .\scripts\package.ps1 -SkipCompile
#>

[CmdletBinding()]
param(
  [switch]$SkipCompile,
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
if (-not $OutDir) { $OutDir = $repo }

$pkgJson = [System.IO.File]::ReadAllText((Join-Path $repo 'package.json'), [System.Text.Encoding]::UTF8)
$pkg = $pkgJson | ConvertFrom-Json
$name = $pkg.name
$version = $pkg.version
$displayName = $pkg.displayName
$description = $pkg.description
$engine = $pkg.engines.vscode

function Escape-Xml([string]$value) {
  if ($null -eq $value) { return '' }
  return $value.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;').Replace("'", '&apos;')
}

if (-not $SkipCompile) {
  Write-Host '==> Compiling TypeScript' -ForegroundColor Cyan
  $tsc = Join-Path $repo 'node_modules\.bin\tsc.cmd'
  if (Test-Path $tsc) {
    & $tsc -p (Join-Path $repo 'tsconfig.json') 2>&1 | Out-String | Write-Host
  } else {
    & npx --no-install tsc -p (Join-Path $repo 'tsconfig.json') 2>&1 | Out-String | Write-Host
  }
  if ($LASTEXITCODE -ne 0) {
    throw "TypeScript compilation failed (exit $LASTEXITCODE)"
  }
}
foreach ($required in @('out\extension.js', 'resources\update-libs.ps1', 'resources\launch-helper.ps1')) {
  if (-not (Test-Path (Join-Path $repo $required))) {
    throw "Missing build output: $required"
  }
}

Write-Host "==> Packaging $name-$version.vsix" -ForegroundColor Cyan
$stage = Join-Path $repo '_vsix'
Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path (Join-Path $stage 'extension\out') | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $stage 'extension\resources') | Out-Null

Copy-Item (Join-Path $repo 'package.json') (Join-Path $stage 'extension\')
Copy-Item (Join-Path $repo 'out\extension.js') (Join-Path $stage 'extension\out\')
foreach ($f in Get-ChildItem (Join-Path $repo 'resources') -File) {
  Copy-Item $f.FullName (Join-Path $stage 'extension\resources\')
}
foreach ($f in @('README.md', 'LICENSE')) {
  $p = Join-Path $repo $f
  if (Test-Path $p) { Copy-Item $p (Join-Path $stage 'extension\') }
}

$manifest = @"
<?xml version="1.0" encoding="utf-8"?>
<PackageManifest Version="2.0.0" xmlns="http://schemas.microsoft.com/developer/vsx-schema/2011" xmlns:d="http://schemas.microsoft.com/developer/vsx-schema-design/2011">
  <Metadata>
    <Identity Language="en-US" Id="$name" Version="$version" Publisher="$($pkg.publisher)" />
    <DisplayName>$(Escape-Xml $displayName)</DisplayName>
    <Description xml:space="preserve">$(Escape-Xml $description)</Description>
    <Tags>arduino,library,update,cli</Tags>
    <Categories>Other</Categories>
    <GalleryFlags>Public</GalleryFlags>
    <Properties>
      <Property Id="Microsoft.VisualStudio.Code.Engine" Value="$engine" />
      <Property Id="Microsoft.VisualStudio.Code.ExtensionKind" Value="workspace" />
      <Property Id="Microsoft.VisualStudio.Services.Content.Pricing" Value="Free"/>
    </Properties>
    <License>extension/LICENSE</License>
  </Metadata>
  <Installation>
    <InstallationTarget Id="Microsoft.VisualStudio.Code"/>
  </Installation>
  <Dependencies/>
  <Assets>
    <Asset Type="Microsoft.VisualStudio.Code.Manifest" Path="extension/package.json" Addressable="true" />
    <Asset Type="Microsoft.VisualStudio.Services.Content.Details" Path="extension/README.md" Addressable="true" />
  </Assets>
</PackageManifest>
"@
[System.IO.File]::WriteAllText((Join-Path $stage 'extension.vsixmanifest'), ($manifest -replace "`r?`n", "`r`n"), (New-Object System.Text.UTF8Encoding($false)))

$ct = '<?xml version="1.0" encoding="utf-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="json" ContentType="application/json"/><Default Extension="js" ContentType="application/javascript"/><Default Extension="md" ContentType="text/markdown"/><Default Extension="ps1" ContentType="text/plain"/><Default Extension="vsixmanifest" ContentType="text/xml"/></Types>'
[System.IO.File]::WriteAllText((Join-Path $stage '[Content_Types].xml'), $ct, (New-Object System.Text.UTF8Encoding($false)))

$vsix = Join-Path $OutDir "$name-$version.vsix"
Remove-Item $vsix -ErrorAction SilentlyContinue
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory($stage, $vsix)
Remove-Item $stage -Recurse -Force

Write-Host "==> Done: $vsix ($([math]::Round((Get-Item $vsix).Length / 1KB, 1)) KB)" -ForegroundColor Green
Write-Host ''
Write-Host 'Install with scripts\install.ps1, then restart Arduino IDE.'
