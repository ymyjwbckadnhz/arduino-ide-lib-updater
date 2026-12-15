<#
.SYNOPSIS
  Smoke-test the WMIC compatibility shim.

.EXAMPLE
  .\wmic-compat\test.ps1
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$exe = Join-Path $root 'dist\wmic.exe'
if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) {
  & (Join-Path $root 'build.ps1')
}
if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) {
  throw "Shim not built: $exe"
}

function Assert-True {
  param([bool]$Condition, [string]$Message)
  if (-not $Condition) { throw "ASSERT FAILED: $Message" }
  Write-Host "ok - $Message"
}

# 1. ParentProcessId query
$ppid = @(& $exe process get ParentProcessId)
Assert-True ($LASTEXITCODE -eq 0) 'ppid query exits 0'
Assert-True ($ppid.Count -gt 1) 'ppid query returns data rows'
Assert-True ($ppid[0].Trim() -eq 'ParentProcessId') 'ppid header is ParentProcessId'
Assert-True (($ppid[1].Trim() -match '^\d+$')) 'ppid row is numeric'

# 2. Full process query
$rows = @(& $exe PROCESS GET Name,ProcessId,ParentProcessId,Status)
Assert-True ($LASTEXITCODE -eq 0) 'process query exits 0'
Assert-True ($rows.Count -gt 1) 'process query returns data rows'
Assert-True ($rows[0].Trim() -eq 'Name ProcessId ParentProcessId Status') 'process header is correct'
$badRows = @()
foreach ($line in $rows | Select-Object -Skip 1) {
  if (-not $line.Trim()) { continue }
  $parts = $line.Trim() -split '\s+'
  if ($parts.Count -ne 4) { $badRows += $line }
}
Assert-True ($badRows.Count -eq 0) "all process rows have 4 columns (bad: $($badRows.Count))"
$self = Get-CimInstance Win32_Process -Filter "ProcessId=$PID"
$selfRow = $rows | Where-Object { $_ -split '\s+' | Select-Object -Index 1 | ForEach-Object { $_ -eq [string]$PID } } | Select-Object -First 1
Assert-True ($null -ne $selfRow) 'process query includes the current PowerShell PID'
Assert-True ($selfRow -match ('\s' + [string]$PID + '\s' + [string]$self.ParentProcessId + '\s')) 'current PID/PPID pair is correct'

# 3. Network interface query
$nics = @(& $exe nic get NetConnectionID)
Assert-True ($LASTEXITCODE -eq 0) 'nic query exits 0'
Assert-True ($nics.Count -gt 1) 'nic query returns at least one interface'
Assert-True ($nics[0].Trim() -eq 'NetConnectionID') 'nic header is NetConnectionID'

# 4. Unknown query is a silent success
& $exe os get caption > $null
Assert-True ($LASTEXITCODE -eq 0) 'unknown query exits 0'

Write-Host ''
Write-Host 'WMIC shim tests passed.' -ForegroundColor Green
