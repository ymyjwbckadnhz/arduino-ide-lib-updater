<#
.SYNOPSIS
  Hidden launcher used by the Arduino Lib Updater plugin.

.DESCRIPTION
  The Arduino IDE plugin host is an Electron/Node process. A console helper
  started directly by it (detached or not) either fails to run properly or is
  terminated together with the IDE. This launcher is started hidden, uses
  Start-Process to open the real helper in its own visible console window,
  and exits immediately. The helper then keeps running after the IDE exits.

  The helper is expected next to this script as update-libs.ps1.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$IdeExe,
  [Parameter(Mandatory = $true)][string]$Cli,
  [Parameter(Mandatory = $true)][string]$Config,
  [Parameter(Mandatory = $true)][string]$LogFile,
  [Parameter(Mandatory = $true)][string]$ResultFile,
  [Parameter(Mandatory = $true)][string]$ReadyFile,
  [int]$Retries = 3,
  [int]$AttemptTimeoutSec = 300,
  [int]$CloseTimeoutSec = 45,
  [switch]$SkipIndexUpdate,
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

function Quote-Arg {
  param([string]$Value)
  if ($Value -notmatch '[\s"]') { return $Value }
  return '"' + ($Value -replace '"', '\"') + '"'
}

function Write-LauncherError {
  param([string]$Message)
  try {
    $dir = Split-Path -Parent $LogFile
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
      New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    $line = '[{0}] LAUNCHER ERROR: {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
    [System.IO.File]::AppendAllText($LogFile, $line + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
  } catch { }
}

try {
  $helper = Join-Path $PSScriptRoot 'update-libs.ps1'
  if (-not (Test-Path -LiteralPath $helper -PathType Leaf)) {
    throw "Helper script not found: $helper"
  }

  $ps = Join-Path $PSHOME 'powershell.exe'
  if (-not (Test-Path -LiteralPath $ps -PathType Leaf)) { $ps = 'powershell.exe' }

  $argList = @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Quote-Arg $helper),
    '-IdeExe', (Quote-Arg $IdeExe),
    '-Cli', (Quote-Arg $Cli),
    '-Config', (Quote-Arg $Config),
    '-LogFile', (Quote-Arg $LogFile),
    '-ResultFile', (Quote-Arg $ResultFile),
    '-ReadyFile', (Quote-Arg $ReadyFile),
    '-Retries', [string]$Retries,
    '-AttemptTimeoutSec', [string]$AttemptTimeoutSec,
    '-CloseTimeoutSec', [string]$CloseTimeoutSec
  )
  if ($SkipIndexUpdate) { $argList += '-SkipIndexUpdate' }
  if ($DryRun) { $argList += '-DryRun' }

  $argLine = $argList -join ' '
  Start-Process -FilePath $ps -ArgumentList $argLine -WindowStyle Normal | Out-Null
  exit 0
} catch {
  Write-LauncherError $_.Exception.Message
  exit 1
}
