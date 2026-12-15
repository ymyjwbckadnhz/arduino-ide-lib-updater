# Troubleshooting

## First place to look

All plugin logs are in:

```
%LOCALAPPDATA%\ArduinoLibUpdater\
```

- `update-*.log` — one file per update: CLI output, retries, close/reopen lifecycle;
- `plugin.log` — extension activation, launcher spawn, result consumption;
- `last-result.json` — present only while a result is waiting to be consumed.

The helper's console window also shows live progress. Do **not** close it while
an update is in progress.

## IDE reopens with no board configuration, and closing it does not work

This was the symptom of the IDE stalling during startup, before it reached
`ready`. The board selection itself was still saved in Arduino IDE's Local
Storage; it simply was not loaded into the half-started UI.

Since v1.0.0 (Explorer relaunch), the helper starts the new IDE through
`explorer.exe` and waits for the plugin to load. This was tested end-to-end:
old IDE running → helper closes it → CLI update → Explorer relaunch → UI ready
in ~8 seconds.

If it still happens:

1. Close Arduino IDE and start it normally from the desktop shortcut.
2. Verify the board/port are present. The selected board and port are stored in:
   `%APPDATA%\arduino-ide\Local Storage\leveldb` (do not edit this database manually).
3. If the IDE is stuck at `initialized_layout` and will not close, end it from
   Task Manager, then start it again. State written by the plugin before the
   restart is on disk; the result notification will appear when the plugin loads.

> Never use the built-in “全部安装 / Install All” prompt for bulk updates; that is
> the workflow this plugin replaces.

## “无法启动更新助手 / helper did not start”

Check `plugin.log` for the launcher command and the latest `update-*.log` for a
`LAUNCHER ERROR` line.

Common causes:

- **PowerShell blocked by security software.** Allow `powershell.exe` to execute
  the scripts under `%USERPROFILE%\.arduinoIDE\deployedPlugins\arduino-lib-updater-*\extension\resources\`.
- **PowerShell execution policy.** The plugin already passes
  `-ExecutionPolicy Bypass`; a machine-wide AppLocker/WDAC policy can still block
  it.
- **A previous updater is still running.** Check for
  `%LOCALAPPDATA%\ArduinoLibUpdater\updater.lock`; its PID should be a
  PowerShell process. Close the stale helper and retry.
- **Missing helper resource.** Re-run `scripts\install.ps1` and restart Arduino IDE.

## CLI update fails

Look at the end of the latest `update-*.log`:

- `proxyconnect tcp ... connection refused` — the proxy configured in
  `%USERPROFILE%\.arduinoIDE\arduino-cli.yaml` is not running. Start Clash (or
  whichever proxy is configured) before updating. The confirmation dialog also
  warns if a configured local proxy is unreachable.
- HTTP 4xx/5xx or `i/o timeout` — network/CDN problem. The helper retries the
  whole `lib upgrade` command; after all retries it reports failure and reopens
  the IDE.
- `lib update-index` failure alone is tolerated: the helper continues with the
  cached library index and reports a warning if the upgrade succeeds.

## “The IDE did not exit within 45 seconds”

The helper closes IDE windows with the normal window-close request
(`CloseMainWindow`) and waits. It does not force-kill in the normal path. Close
any save/confirm dialogs, then retry.

## IDE reopening hangs or shows an empty UI

The helper has a 60-second readiness watchdog and retries once. If both attempts
fail, it shows an error dialog. The IDE may have been closed during recovery; run
it manually from the desktop shortcut. The result is still stored in
`last-result.json`; the plugin will show it when the IDE starts.

## `spawn wmic.exe ENOENT`

Windows 11 24H2 and later no longer install `wmic.exe` by default. Arduino IDE 2's
Theia backend uses it to clean up child processes when closing, so the backend
logs an uncaught exception:

```
Uncaught Exception: Error: spawn wmic.exe ENOENT
```

This is a separate issue from the library-update logic. Options:

1. Install the WMIC compatibility layer from this repo (recommended if the
   Windows optional feature is unavailable):
   ```powershell
   .\wmic-compat\build.ps1
   .\wmic-compat\install.ps1 -AddToUserPath
   ```
   Restart Arduino IDE and, if necessary, `explorer.exe` or sign out/in so new
   processes receive the updated user PATH.
2. Install Windows' WMIC optional feature if your build still offers it.

The shim only implements the queries Arduino IDE uses; it is not a full WMIC
replacement. See [../wmic-compat/README.md](../wmic-compat/README.md).

## Collect logs for an issue report

```powershell
$logDir = Join-Path $env:LOCALAPPDATA 'ArduinoLibUpdater'
Get-ChildItem $logDir | Sort-Object LastWriteTime -Descending | Select-Object -First 10
Compress-Archive -Path $logDir -DestinationPath (Join-Path $env:TEMP 'arduino-lib-updater-logs.zip') -Force
```

Remove any proxy credentials, paths or private sketch names before posting logs
publicly.

## Uninstall

1. Close Arduino IDE.
2. Delete the plugin files:
   `%USERPROFILE%\.arduinoIDE\plugins\arduino-lib-updater-*.vsix` and
   `%USERPROFILE%\.arduinoIDE\deployedPlugins\arduino-lib-updater-*`.
3. Optionally delete `%LOCALAPPDATA%\ArduinoLibUpdater\` (logs/state).
4. If the WMIC shim was installed, run `.\wmic-compat\install.ps1 -Uninstall`.
5. Restart Arduino IDE.
