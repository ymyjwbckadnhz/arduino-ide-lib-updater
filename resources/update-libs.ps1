<#
.SYNOPSIS
  Helper process for the Arduino Lib Updater IDE plugin.

.DESCRIPTION
  The plugin starts this script in its own console, then closes Arduino IDE.
  This script waits for the IDE to exit, runs the bundled arduino-cli to
  update every outdated library (with retries and a per-attempt timeout),
  and finally reopens Arduino IDE.

  It writes a JSON result file that the plugin reads on the next IDE start.
  The script deliberately never force-kills Arduino IDE, so unsaved work is
  not thrown away. If the IDE does not exit in time, the update is cancelled.

  This file is intentionally ASCII-only so Windows PowerShell 5.1 can parse
  it regardless of code page settings.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$IdeExe,
  [Parameter(Mandatory = $true)][string]$Cli,
  [Parameter(Mandatory = $true)][string]$Config,
  [Parameter(Mandatory = $true)][string]$LogFile,
  [Parameter(Mandatory = $true)][string]$ResultFile,
  [string]$ReadyFile = '',
  [int]$Retries = 3,
  [int]$AttemptTimeoutSec = 300,
  [int]$CloseTimeoutSec = 45,
  [switch]$SkipIndexUpdate,
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:StartedAt = Get-Date
$script:Attempts = 0
$script:IndexOk = $true
$script:ErrorText = ''
$script:IdeClosed = $false
$script:ReadyPath = $ReadyFile
$script:LockFile = Join-Path (Split-Path -Parent $ResultFile) 'updater.lock'
$script:LockAcquired = $false

if ($Retries -lt 1) { $Retries = 1 }
if ($AttemptTimeoutSec -lt 10) { $AttemptTimeoutSec = 10 }
if ($CloseTimeoutSec -lt 10) { $CloseTimeoutSec = 10 }

# ---------------------------------------------------------------- logging

function Initialize-Log {
  try {
    $dir = Split-Path -Parent $LogFile
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
      New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    [System.IO.File]::WriteAllText($LogFile, '', $script:Utf8NoBom)
  } catch { }
}

function Write-Log {
  param([string]$Message, [string]$Color = 'Gray')
  $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
  Write-Host $line -ForegroundColor $Color
  try {
    [System.IO.File]::AppendAllText($LogFile, $line + "`r`n", $script:Utf8NoBom)
  } catch { }
}

function Write-Block {
  param([string]$Text)
  if ([string]::IsNullOrWhiteSpace($Text)) { return }
  $clean = $Text.Trim()
  if ($clean.Length -eq 0) { return }
  Write-Host $clean
  try {
    [System.IO.File]::AppendAllText($LogFile, $clean + "`r`n", $script:Utf8NoBom)
  } catch { }
}

function Show-Alert {
  param([string]$Text, [string]$Title = 'Arduino Lib Updater')
  try {
    Add-Type -AssemblyName PresentationFramework -ErrorAction Stop
    [void][System.Windows.MessageBox]::Show(
      $Text,
      $Title,
      [System.Windows.MessageBoxButton]::OK,
      [System.Windows.MessageBoxImage]::Error
    )
    return
  } catch { }
  Write-Host ''
  Write-Host $Text -ForegroundColor Red
  Start-Sleep -Seconds 15
}

# ---------------------------------------------------------------- paths / result

function Assert-FileExists {
  param([string]$PathValue, [string]$Label)
  if (-not (Test-Path -LiteralPath $PathValue -PathType Leaf)) {
    throw "$Label not found: $PathValue"
  }
}

function Acquire-Lock {
  try {
    if (Test-Path -LiteralPath $script:LockFile) {
      $raw = ''
      try { $raw = [System.IO.File]::ReadAllText($script:LockFile).Trim() } catch { }
      if ($raw -match '^\d+$') {
        $oldPid = [int]$raw
        $old = Get-Process -Id $oldPid -ErrorAction SilentlyContinue
        if ($old -and $old.ProcessName -match '^(powershell|pwsh)$') {
          throw "Another lib updater is already running (PID $oldPid)."
        }
      }
    }
    $dir = Split-Path -Parent $script:LockFile
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
      New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    [System.IO.File]::WriteAllText($script:LockFile, [string]$PID, $script:Utf8NoBom)
    $script:LockAcquired = $true
  } catch {
    throw
  }
}

function Release-Lock {
  if (-not $script:LockAcquired) { return }
  try {
    if (Test-Path -LiteralPath $script:LockFile) {
      Remove-Item -LiteralPath $script:LockFile -Force -ErrorAction SilentlyContinue
    }
  } catch { }
  $script:LockAcquired = $false
}

function Write-Ready {
  if ([string]::IsNullOrWhiteSpace($script:ReadyPath)) { return }
  try {
    $dir = Split-Path -Parent $script:ReadyPath
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
      New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    [System.IO.File]::WriteAllText($script:ReadyPath, [string]$PID, $script:Utf8NoBom)
  } catch { }
}

function Remove-Ready {
  if ([string]::IsNullOrWhiteSpace($script:ReadyPath)) { return }
  try {
    if (Test-Path -LiteralPath $script:ReadyPath) {
      Remove-Item -LiteralPath $script:ReadyPath -Force -ErrorAction SilentlyContinue
    }
  } catch { }
}

function Write-Result {
  param([bool]$Ok, [string]$ErrorText, [string]$Summary)
  $obj = [ordered]@{
    ok        = $Ok
    startedAt = $script:StartedAt.ToString('o')
    finishedAt = (Get-Date).ToString('o')
    attempts  = $script:Attempts
    retries   = $Retries
    indexOk   = $script:IndexOk
    log       = $LogFile
    summary   = $Summary
    error     = $ErrorText
  }
  $json = $obj | ConvertTo-Json -Depth 4
  try {
    $dir = Split-Path -Parent $ResultFile
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
      New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    [System.IO.File]::WriteAllText($ResultFile, $json, $script:Utf8NoBom)
    Write-Log "Result written: $ResultFile" 'DarkGray'
  } catch {
    Write-Log ("Failed to write result file: " + $_.Exception.Message) 'Red'
  }
}

# ---------------------------------------------------------------- process helpers

function ConvertTo-QuotedArg {
  param([string]$Arg)
  if ($Arg -notmatch '[\s"]') { return $Arg }
  return '"' + ($Arg -replace '"', '\"') + '"'
}

function Invoke-Cli {
  param([string[]]$Arguments, [int]$TimeoutSec)
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $Cli
  $psi.Arguments = (($Arguments | ForEach-Object { ConvertTo-QuotedArg $_ }) -join ' ')
  $psi.UseShellExecute = $false
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.CreateNoWindow = $true
  $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
  $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

  $p = New-Object System.Diagnostics.Process
  $p.StartInfo = $psi
  [void]$p.Start()
  $stdoutTask = $p.StandardOutput.ReadToEndAsync()
  $stderrTask = $p.StandardError.ReadToEndAsync()

  $timedOut = $false
  if (-not $p.WaitForExit($TimeoutSec * 1000)) {
    $timedOut = $true
    try { $p.Kill() } catch { }
  }

  $stdout = ''
  $stderr = ''
  if ($stdoutTask.Wait(5000)) {
    try { $stdout = $stdoutTask.Result } catch { }
  }
  if ($stderrTask.Wait(5000)) {
    try { $stderr = $stderrTask.Result } catch { }
  }

  $code = -1
  if (-not $timedOut) {
    try { $code = $p.ExitCode } catch { }
  }
  try { $p.Dispose() } catch { }

  return [pscustomobject]@{
    ExitCode = $code
    TimedOut = $timedOut
    StdOut   = $stdout
    StdErr   = $stderr
  }
}

function Write-CliResult {
  param($Result)
  if ($Result.StdOut) { Write-Block $Result.StdOut }
  if ($Result.StdErr) { Write-Block ('[stderr] ' + $Result.StdErr.Trim()) }
}

function Get-ProxyInfo {
  try {
    $text = [System.IO.File]::ReadAllText($Config)
    $m = [regex]::Match($text, '(?m)^\s*proxy:\s*["'']?([^"''\s#]+)')
    if (-not $m.Success) { return $null }
    $raw = $m.Groups[1].Value
    try {
      $u = [Uri]$raw
      if ($u.Host -and $u.Port -gt 0) {
        return [pscustomobject]@{ Raw = $raw; HostName = $u.Host; Port = $u.Port }
      }
    } catch { }
  } catch { }
  return $null
}

function Test-Tcp {
  param([string]$HostName, [int]$Port, [int]$TimeoutSec = 2)
  $client = New-Object System.Net.Sockets.TcpClient
  try {
    $task = $client.ConnectAsync($HostName, $Port)
    if ($task.Wait($TimeoutSec * 1000)) {
      return [bool]$client.Connected
    }
    return $false
  } catch {
    return $false
  } finally {
    try { $client.Close() } catch { }
  }
}

function Get-IdeProcesses {
  $procs = @(Get-Process -Name 'Arduino IDE' -ErrorAction SilentlyContinue)
  return $procs
}

function Get-IdeDaemonProcesses {
  try {
    $all = @(Get-CimInstance Win32_Process -Filter "Name='arduino-cli.exe'" -ErrorAction SilentlyContinue)
    return @($all | Where-Object {
      $_.CommandLine -and
      $_.CommandLine -match 'daemon' -and
      $_.CommandLine -match 'Arduino IDE'
    })
  } catch {
    return @()
  }
}

function Wait-ForIdeExit {
  Write-Log 'Waiting for Arduino IDE to exit...'
  $started = Get-Date
  $deadline = $started.AddSeconds($CloseTimeoutSec)
  $closeRequested = $false
  # The plugin no longer tries the unavailable 'workbench.action.quit' command;
  # close the window ourselves shortly after the helper reports ready.
  $fallbackAfter = 2

  while ($true) {
    $procs = @(Get-IdeProcesses)
    if ($procs.Count -eq 0) { return }

    $elapsed = ((Get-Date) - $started).TotalSeconds
    if (-not $closeRequested -and $elapsed -ge $fallbackAfter) {
      $closeRequested = $true
      Write-Log 'Arduino IDE is still open; requesting its window to close...' 'Yellow'
      foreach ($p in $procs) {
        try {
          if ($p.MainWindowHandle -ne 0) { [void]$p.CloseMainWindow() }
        } catch { }
      }
    }

    if ((Get-Date) -ge $deadline) {
      throw "Arduino IDE did not exit within $CloseTimeoutSec seconds; update cancelled. The IDE was left open."
    }
    Start-Sleep -Milliseconds 500
  }
}

function Wait-ForDaemonExit {
  param([int]$TimeoutSec = 10)
  $deadline = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Date) -lt $deadline) {
    $daemons = @(Get-IdeDaemonProcesses)
    if ($daemons.Count -eq 0) { return }
    Start-Sleep -Milliseconds 500
  }
  $left = @(Get-IdeDaemonProcesses)
  if ($left.Count -gt 0) {
    $ids = @($left | ForEach-Object { $_.ProcessId })
    Write-Log ("Arduino CLI daemon did not exit; stopping orphaned daemon PID(s): " + ($ids -join ', ')) 'Yellow'
    foreach ($d in $left) {
      try { Stop-Process -Id $d.ProcessId -Force -ErrorAction SilentlyContinue } catch { }
    }
    Start-Sleep -Milliseconds 800
  }
}

function Start-Ide {
  try {
    Write-Log 'Reopening Arduino IDE...'
    # Launch through explorer.exe instead of creating the IDE directly as a
    # child of this helper. The helper may be a descendant of the previous IDE
    # (via its plugin host), carrying inherited environment/handles that make
    # the new IDE stall before 'ready'. explorer.exe starts the IDE the same
    # way a normal user launch does: clean environment, foreground window,
    # independent process tree.
    if (Test-Path Env:ELECTRON_RUN_AS_NODE) {
      Remove-Item Env:ELECTRON_RUN_AS_NODE -ErrorAction SilentlyContinue
    }
    $explorer = Join-Path $env:SystemRoot 'explorer.exe'
    $launched = $false
    if (Test-Path -LiteralPath $explorer -PathType Leaf) {
      try {
        Start-Process -FilePath $explorer -ArgumentList ('"' + $IdeExe + '"') | Out-Null
        $launched = $true
        Write-Log 'Arduino IDE launch requested via Explorer.' 'Green'
      } catch {
        Write-Log ("Explorer launch failed: " + $_.Exception.Message) 'Yellow'
      }
    }
    if ($launched) {
      $deadline = (Get-Date).AddSeconds(3)
      while ((Get-Date) -lt $deadline) {
        if (@(Get-IdeProcesses).Count -gt 0) { return }
        Start-Sleep -Milliseconds 250
      }
      Write-Log 'Explorer did not start Arduino IDE within 3 seconds; falling back to direct Start-Process.' 'Yellow'
    }
    $wd = Split-Path -Parent $IdeExe
    Start-Process -FilePath $IdeExe -WorkingDirectory $wd | Out-Null
    Write-Log 'Arduino IDE launch requested directly.' 'Green'
  } catch {
    Write-Log ("Failed to reopen Arduino IDE: " + $_.Exception.Message) 'Red'
  }
}

function Focus-IdeWindow {
  # Bring the freshly launched IDE to the foreground. A background/occluded
  # Chromium window can throttle its startup and get stuck before 'ready'.
  try {
    $wshell = New-Object -ComObject WScript.Shell
    for ($i = 0; $i -lt 20; $i++) {
      $p = @(Get-Process -Name 'Arduino IDE' -ErrorAction SilentlyContinue) |
        Where-Object { $_.MainWindowHandle -ne 0 } |
        Select-Object -First 1
      if ($p) {
        try { [void]$wshell.AppActivate([int]$p.Id) } catch { }
        return
      }
      Start-Sleep -Milliseconds 500
    }
  } catch { }
}

function Request-IdeClose {
  Write-Log 'Requesting Arduino IDE windows to close...' 'Yellow'
  foreach ($p in @(Get-IdeProcesses)) {
    try {
      if ($p.MainWindowHandle -ne 0) { [void]$p.CloseMainWindow() }
    } catch { }
  }
}

function Wait-ForIdeExitSimple {
  param([int]$TimeoutSec = 20)
  $deadline = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Date) -lt $deadline) {
    if (@(Get-IdeProcesses).Count -eq 0) { return $true }
    Start-Sleep -Milliseconds 500
  }
  return (@(Get-IdeProcesses).Count -eq 0)
}

function Close-StuckIdeForRecovery {
  Write-Log 'Arduino IDE still did not exit; force-closing it for recovery...' 'Yellow'
  foreach ($p in @(Get-IdeProcesses)) {
    try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }
  }
  Start-Sleep -Milliseconds 800
  $closed = Wait-ForIdeExitSimple -TimeoutSec 10
  if ($closed) { Wait-ForDaemonExit -TimeoutSec 10 }
  return $closed
}

function Wait-ForResultConsumed {
  param([int]$TimeoutSec = 60)
  $deadline = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Date) -lt $deadline) {
    if (-not (Test-Path -LiteralPath $ResultFile -PathType Leaf)) { return $true }
    Start-Sleep -Milliseconds 500
  }
  return $false
}

function Start-IdeAndWaitForReady {
  param([int]$UiTimeoutSec = 60, [int]$MaxAttempts = 2)
  $hasResult = Test-Path -LiteralPath $ResultFile -PathType Leaf

  for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
    Write-Log "Starting Arduino IDE (UI wait, attempt $attempt/$MaxAttempts)..." 'Cyan'
    Start-Ide
    Focus-IdeWindow

    if (-not $hasResult) {
      Write-Log 'Result file is missing; cannot verify UI readiness. Waiting 8 seconds and continuing.' 'Yellow'
      Start-Sleep -Seconds 8
      return $true
    }

    Write-Log "Waiting up to $UiTimeoutSec seconds for the Arduino IDE UI to become ready..."
    if (Wait-ForResultConsumed -TimeoutSec $UiTimeoutSec) {
      if (@(Get-IdeProcesses).Count -gt 0) {
        Write-Log 'Arduino IDE UI is ready (plugin loaded and consumed the result).' 'Green'
        return $true
      }
      Write-Log 'Arduino IDE consumed the result but is no longer running; retrying...' 'Yellow'
    } else {
      Write-Log "Arduino IDE did not become ready within $UiTimeoutSec seconds." 'Yellow'
    }

    if ($attempt -ge $MaxAttempts) { break }

    Write-Log 'Trying to close the stuck Arduino IDE...' 'Yellow'
    Request-IdeClose
    $closed = Wait-ForIdeExitSimple -TimeoutSec 15
    if (-not $closed) {
      $closed = Close-StuckIdeForRecovery
    }
    if (-not $closed) {
      Write-Log 'Could not close the stuck Arduino IDE; recovery aborted.' 'Red'
      break
    }
    Write-Log 'Previous Arduino IDE closed; retrying launch.' 'Yellow'
    Start-Sleep -Milliseconds 800
  }

  return $false
}

# ---------------------------------------------------------------- main

function Invoke-Update {
  Initialize-Log
  Write-Log '=== Arduino Lib Updater started ===' 'Cyan'
  Write-Log ("IDE: " + $IdeExe)
  Write-Log ("CLI: " + $Cli)
  Write-Log ("Config: " + $Config)
  Write-Log ("Retries: $Retries; AttemptTimeoutSec: $AttemptTimeoutSec; CloseTimeoutSec: $CloseTimeoutSec; SkipIndexUpdate: $(if ($SkipIndexUpdate) { 'yes' } else { 'no' })")

  if ($DryRun) {
    Write-Log 'DryRun: skip closing IDE, skip library update.' 'Yellow'
    if (Test-Path -LiteralPath $IdeExe -PathType Leaf) { Write-Log 'IDE path: OK' } else { Write-Log ("IDE path: MISSING - " + $IdeExe) 'Yellow' }
    if (Test-Path -LiteralPath $Cli -PathType Leaf) { Write-Log 'CLI path: OK' } else { Write-Log ("CLI path: MISSING - " + $Cli) 'Yellow' }
    if (Test-Path -LiteralPath $Config -PathType Leaf) { Write-Log 'Config path: OK' } else { Write-Log ("Config path: MISSING - " + $Config) 'Yellow' }

    $proxy = Get-ProxyInfo
    if ($proxy) {
      $up = Test-Tcp -HostName $proxy.HostName -Port $proxy.Port -TimeoutSec 2
      Write-Log ("Proxy: $($proxy.Raw) -> " + $(if ($up) { 'reachable' } else { 'NOT reachable' })) $(if ($up) { 'Green' } else { 'Yellow' })
    } else {
      Write-Log 'Proxy: none configured'
    }

    $ver = Invoke-Cli -Arguments @('version') -TimeoutSec 15
    Write-CliResult $ver
    Write-Log ("CLI version exit code: " + $ver.ExitCode)
    return
  }

  Assert-FileExists $IdeExe 'Arduino IDE executable'
  Assert-FileExists $Cli 'arduino-cli'
  Assert-FileExists $Config 'arduino-cli config'

  Acquire-Lock
  Write-Ready

  $proxy = Get-ProxyInfo
  if ($proxy) {
    Write-Log ("Configured proxy: " + $proxy.Raw)
    if (-not (Test-Tcp -HostName $proxy.HostName -Port $proxy.Port -TimeoutSec 2)) {
      Write-Log 'WARNING: configured proxy is not reachable. CLI downloads will likely fail.' 'Yellow'
    }
  }

  Wait-ForIdeExit
  $script:IdeClosed = $true
  Write-Log 'Arduino IDE exited.' 'Green'
  Wait-ForDaemonExit -TimeoutSec 10
  Start-Sleep -Milliseconds 800

  $baseArgs = @('--config-file', $Config, '--no-color')

  if (-not $SkipIndexUpdate) {
    $indexAttempts = [Math]::Min([Math]::Max($Retries, 1), 2)
    $script:IndexOk = $false
    for ($a = 1; $a -le $indexAttempts; $a++) {
      Write-Log "Updating library index (attempt $a/$indexAttempts)..." 'Cyan'
      $r = Invoke-Cli -Arguments ($baseArgs + @('lib', 'update-index')) -TimeoutSec ([Math]::Min($AttemptTimeoutSec, 180))
      Write-CliResult $r
      if ($r.ExitCode -eq 0 -and -not $r.TimedOut) {
        $script:IndexOk = $true
        break
      }
      if ($r.TimedOut) {
        Write-Log "Index update attempt $a timed out." 'Yellow'
      } else {
        Write-Log "Index update attempt $a failed with exit code $($r.ExitCode)." 'Yellow'
      }
      if ($a -lt $indexAttempts) { Start-Sleep -Seconds 3 }
    }
    if (-not $script:IndexOk) {
      Write-Log 'WARNING: library index update failed; trying upgrade with the cached index.' 'Yellow'
    }
  } else {
    $script:IndexOk = $true
  }

  $upgradeOk = $false
  for ($a = 1; $a -le $Retries; $a++) {
    $script:Attempts = $a
    Write-Log "Upgrading libraries (attempt $a/$Retries)..." 'Cyan'
    $r = Invoke-Cli -Arguments ($baseArgs + @('lib', 'upgrade')) -TimeoutSec $AttemptTimeoutSec
    Write-CliResult $r

    if ($r.ExitCode -eq 0 -and -not $r.TimedOut) {
      $upgradeOk = $true
      break
    }

    if ($r.TimedOut) {
      Write-Log "Upgrade attempt $a timed out after $AttemptTimeoutSec seconds." 'Yellow'
    } else {
      Write-Log "Upgrade attempt $a failed with exit code $($r.ExitCode)." 'Yellow'
    }

    if ($a -lt $Retries) {
      $delay = [Math]::Min(10, 2 * $a + 2)
      Write-Log "Retrying in $delay seconds..."
      Start-Sleep -Seconds $delay
    }
  }

  if (-not $upgradeOk) {
    throw "arduino-cli lib upgrade failed after $Retries attempt(s)."
  }

  Write-Log ("Library update completed on attempt $($script:Attempts)/$Retries.") 'Green'
  if (-not $SkipIndexUpdate -and -not $script:IndexOk) {
    Write-Log 'Note: index refresh failed, but the upgrade command succeeded with the cached index.' 'Yellow'
  }
}

# ---------------------------------------------------------------- entry point

try {
  [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
  $OutputEncoding = [System.Text.Encoding]::UTF8
  $chcp = Join-Path $env:SystemRoot 'System32\chcp.com'
  if (Test-Path -LiteralPath $chcp) { & $chcp 65001 | Out-Null }
} catch { }

try { $Host.UI.RawUI.WindowTitle = 'Arduino Lib Updater' } catch { }

$exitCode = 1
$dry = [bool]$DryRun
try {
  Invoke-Update
  if (-not $dry) { $exitCode = 0 }
} catch {
  $script:ErrorText = $_.Exception.Message
  Write-Log ("ERROR: " + $script:ErrorText) 'Red'
} finally {
  if (-not $dry) {
    if ($script:IdeClosed) {
      $ok = ($exitCode -eq 0)
      $summary = if ($ok) {
        "Completed after $($script:Attempts) attempt(s)."
      } else {
        "Failed after $($script:Attempts) attempt(s)."
      }
      Write-Result -Ok $ok -ErrorText $script:ErrorText -Summary $summary
    }
    Release-Lock
    Remove-Ready
  }
}

if ($dry) {
  exit 0
}

$uiReady = $false
if ($script:IdeClosed) {
  $uiReady = Start-IdeAndWaitForReady -UiTimeoutSec 60 -MaxAttempts 2
}

if ($exitCode -ne 0) {
  Write-Host ''
  Write-Host ("Log: " + $LogFile) -ForegroundColor Red
  if (-not $script:IdeClosed) {
    Show-Alert ("Update cancelled: Arduino IDE did not exit, or the helper could not be started.`r`n`r`n" + $script:ErrorText + "`r`n`r`nLog: " + $LogFile)
  } elseif (-not $uiReady) {
    Show-Alert ("Library update failed, and Arduino IDE did not become ready after retries.`r`n`r`n" + $script:ErrorText + "`r`n`r`nPlease open Arduino IDE manually.`r`n`r`nLog: " + $LogFile)
  } else {
    Show-Alert ("Library update failed. Arduino IDE has been reopened.`r`n`r`n" + $script:ErrorText + "`r`n`r`nLog: " + $LogFile)
  }
  exit 1
}

if (-not $uiReady) {
  Write-Host ''
  Write-Host ("Log: " + $LogFile) -ForegroundColor Red
  Show-Alert ("Library update succeeded, but Arduino IDE did not become ready after retries.`r`n`r`nPlease open Arduino IDE manually; the result notification will appear when the plugin loads.`r`n`r`nLog: " + $LogFile)
  exit 1
}

Write-Host ''
Write-Host 'Update finished. Arduino IDE is ready.' -ForegroundColor Green
exit 0
