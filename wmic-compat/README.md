# WMIC compatibility shim for Arduino IDE 2

This is a small, optional `wmic.exe` replacement for Windows systems where WMIC is
no longer installed (Windows 11 24H2 and later). It implements only the queries
Arduino IDE 2 uses; it is **not** a general WMIC replacement.

## Why

Arduino IDE 2 is built on Theia/Electron. Its backend uses `wmic.exe` in two
places while cleaning up child processes:

```
wmic process get ParentProcessId
wmic PROCESS GET Name,ProcessId,ParentProcessId,Status
```

The bundled plugin host also probes network connection names:

```
wmic nic get NetConnectionID
```

When `wmic.exe` is absent the backend logs:

```
Uncaught Exception: Error: spawn wmic.exe ENOENT
```

This happens while closing the IDE. It is usually cosmetic, but can leave the
backend in an unclean shutdown state. This shim makes those queries succeed.

## What the shim does

- Enumerates processes with the Windows Toolhelp32 API and outputs the expected
  columns. Process names are made single-token (whitespace replaced with `_`) so
  the caller's whitespace parser stays aligned. Arduino IDE only uses the PIDs.
- Enumerates network interfaces with `System.Net.NetworkInformation`.
- Logs invocations only if the `WMIC_SHIM_LOG` environment variable points to a
  file.
- Returns exit code 0 for known and unknown invocations. Unknown invocations
  produce no output.

## Build

Requires the .NET Framework 4.x C# compiler that ships with Windows
(`%SystemRoot%\Microsoft.NET\Framework64\v4.0.30319\csc.exe`). No .NET SDK or NuGet
is needed.

```powershell
.\wmic-compat\build.ps1
# output: wmic-compat\dist\wmic.exe

.\wmic-compat\test.ps1
# or: npm run test:wmic
```

## Install

The shim installs to:

```
%LOCALAPPDATA%\ArduinoLibUpdater\wmic-compat\wmic.exe
```

Nothing is written to the Arduino IDE installation directory or to the system
PATH.

```powershell
.\wmic-compat\install.ps1
# copies the exe and prints PATH instructions
```

Add the directory to the current user's PATH automatically:

```powershell
.\wmic-compat\install.ps1 -AddToUserPath
```

This writes only the per-user PATH registry value. New processes inherit it.
Restart Arduino IDE; if it still does not pick it up, restart `explorer.exe` or
sign out and back in.

> If a real WMIC is present in `%SystemRoot%\System32` later, Windows resolves
> that one first. The shim does not shadow an installed WMIC.

## Verify

Open a new PowerShell window and run:

```powershell
wmic process get ParentProcessId
wmic PROCESS GET Name,ProcessId,ParentProcessId,Status
wmic nic get NetConnectionID
```

The first line should be the requested header, followed by data rows. To check
which queries Arduino IDE actually calls:

```powershell
$env:WMIC_SHIM_LOG = Join-Path $env:LOCALAPPDATA 'ArduinoLibUpdater\wmic-shim.log'
# restart Arduino IDE, use it, then look at that file
```

## Uninstall

```powershell
.\wmic-compat\install.ps1 -Uninstall
```

This removes the directory and its user PATH entry. It does not touch the system
PATH.

## Scope and safety

- Only the three queries above are implemented; other WMIC commands return no
  output with exit code 0.
- The shim is a normal per-user executable. It runs with the user's privileges.
- Do not put it in `%SystemRoot%\System32` or other system directories.
- Review the C# source in `src/wmic.cs` before deploying; build it yourself if
  you prefer.
- This component is independent of the Arduino IDE Lib Updater plugin. The plugin
  works without it; the shim only reduces IDE shutdown errors.

## Alternative

If your Windows build still offers the optional feature, installing Microsoft's
WMIC feature is preferable to a shim. This repository provides the shim because
recent Windows 11 builds may no longer offer it.
