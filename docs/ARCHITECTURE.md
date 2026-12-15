# Architecture

Arduino IDE Lib Updater is a local Arduino IDE 2 plugin (VS Code/Theia extension)
plus two PowerShell helper scripts. It deliberately does not patch any file under
the Arduino IDE installation directory.

## Components

| Component | File | Role |
|---|---|---|
| Extension | `src/extension.ts` | Status bar button, confirmation, path discovery, launcher spawn, result notification |
| Hidden launcher | `resources/launch-helper.ps1` | Opens the real helper in its own PowerShell console and exits |
| Update helper | `resources/update-libs.ps1` | Closes/waits for the IDE, runs CLI updates, writes result, reopens IDE, waits for UI readiness |
| WMIC shim | `wmic-compat/src/wmic.cs` | Optional compatibility executable for Windows 11 24H2+ |

The compiled extension has no native dependency and is packaged as a VSIX. The
helpers are plain Windows PowerShell 5.1-compatible scripts.

## Startup flow

```
Arduino IDE (plugin-host / extension host)
  │
  │ vscode.commands.executeCommand('arduinoLibUpdater.updateAll')
  ▼
Extension
  ├─ validate paths and proxy
  ├─ show modal confirmation
  ├─ saveAll editors
  ├─ spawn hidden launch-helper.ps1 (node child_process, detached=false, stdio=ignore, windowsHide=true)
  ├─ wait for helper.ready (max 15 seconds)
  └─ return; helper closes the IDE shortly afterwards
        │
        ▼
Hidden launcher
  └─ Start-Process powershell.exe -File update-libs.ps1 ... -WindowStyle Normal
        │
        ▼
Update helper (own console, survives IDE exit)
  ├─ acquire updater.lock
  ├─ pre-checks + proxy check
  ├─ write helper.ready
  ├─ wait for Arduino IDE (all processes) and its CLI daemon to exit
  ├─ arduino-cli lib update-index (optional)
  ├─ arduino-cli lib upgrade (retry + timeout)
  ├─ write last-result.json
  ├─ release updater.lock and remove helper.ready
  ├─ start IDE through explorer.exe
  ├─ wait until the extension deletes last-result.json (UI ready)
  │    └─ timeout: close stuck IDE; force-close only if graceful close fails; retry once
  └─ exit
        │
        ▼
New Arduino IDE
  └─ extension activates, consumes last-result.json, shows notification
```

## Why the helper needs two stages

The Arduino IDE extension host is an Electron/Node process that itself is a child
of the IDE. A console process started directly by it:

- does not run correctly when spawned with `detached: true` on this Electron
  runtime (PowerShell exits without executing the script), and
- is terminated together with the IDE when spawned without detaching.

`launch-helper.ps1` is spawned hidden and uses `Start-Process` to open the real
helper in its own console. The launcher exits immediately; the helper is no
longer a direct child of the IDE's plugin host and survives the IDE shutdown.
This was verified by killing the Electron-as-Node parent while a grandchild
helper was running.

## Why the new IDE is started through explorer.exe

Launching the IDE directly from the helper (a descendant of the old IDE's plugin
host) caused the new IDE to stall at `initialized_layout` and never reach
`ready`. The new instance inherited the old IDE's process context/environment.
Launching through `explorer.exe` is equivalent to a normal desktop double-click:
clean environment, independent process tree and a normal foreground window.
This was verified by a full close → update → Explorer relaunch → ready cycle.

## Readiness protocol

The helper cannot rely on the IDE process merely existing: the frontend may be
stuck before `ready`. Instead it uses the plugin activation as the readiness
signal:

1. helper writes `%LOCALAPPDATA%\ArduinoLibUpdater\last-result.json`;
2. helper starts the IDE;
3. extension's `activate()` waits ~1.2 s, reads the result and deletes the file;
4. helper observes that the file is gone and considers the UI ready.

If the file is not consumed within 60 seconds, the helper treats the IDE as
stuck, closes it and retries once. If the second attempt also fails, the helper
shows an error dialog and stops.

## File protocol

All under `%LOCALAPPDATA%\ArduinoLibUpdater\`:

| File | Written by | Consumed by | Purpose |
|---|---|---|---|
| `helper.ready` | helper | extension | Helper is alive and past startup checks |
| `updater.lock` | helper | both | Prevent concurrent updates; contains PowerShell PID |
| `last-result.json` | helper | extension | Update result + UI-ready signal |
| `update-*.log` | helper | user / extension | Full CLI output and lifecycle |
| `plugin.log` | extension | user | Extension/launcher lifecycle |

`last-result.json` fields:

```json
{
  "ok": true,
  "startedAt": "...",
  "finishedAt": "...",
  "attempts": 1,
  "retries": 3,
  "indexOk": true,
  "log": "...",
  "summary": "...",
  "error": ""
}
```

## Paths and configuration

No user-specific absolute path is hard-coded. The extension derives the IDE
installation from:

1. `vscode.env.appRoot` (the `resources/app` directory of the running IDE), and
2. `process.execPath` if it is `Arduino IDE.exe`.

The CLI is found at `<appRoot>/lib/backend/resources/arduino-cli.exe`; the IDE
executable is `<installRoot>/Arduino IDE.exe`. The CLI config is always
`<user home>/.arduinoIDE/arduino-cli.yaml`, which is Arduino IDE's standard
config location. The helper receives all absolute paths as parameters from the
extension.

## Failure modes

| Failure | Behavior |
|---|---|
| Launcher does not start | Extension shows error and does not close the IDE |
| Helper does not become ready | Extension shows error and does not close the IDE |
| IDE does not close | Helper cancels the update after `CloseTimeoutSec` (default 45 s); no force kill |
| CLI update fails | Retry up to `retries`; if all fail, result `ok=false`, IDE is reopened, error notification is shown |
| IDE does not reach ready | Helper tries to close it, retries once, then shows an error dialog |
| Stuck IDE cannot be closed | Helper force-closes it only during recovery, then retries once |
| User closes helper console | Update aborts; the IDE may stay closed; open the IDE manually |

## WMIC compatibility layer

The optional `wmic-compat` component is independent of the plugin. It provides a
small `wmic.exe` that supports the three queries used by Arduino IDE 2:

- `wmic process get Name,ProcessId,ParentProcessId,Status`
- `wmic process get ParentProcessId`
- `wmic nic get NetConnectionID`

It is installed to a per-user directory and, optionally, added to the user PATH.
It never modifies the system PATH and can be uninstalled. See
[../wmic-compat/README.md](../wmic-compat/README.md).

## Security model

- The plugin runs with the user's privileges, like any Arduino IDE extension.
- The helper executes only the fixed PowerShell scripts bundled with the plugin.
- Paths are validated before spawning.
- The helper never force-kills the IDE during the normal update path; force-close
  is limited to the startup-recovery path.
- Logs can contain local paths and library names; review before posting publicly.
