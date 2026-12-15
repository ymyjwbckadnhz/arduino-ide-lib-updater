# Development

## Prerequisites

- Windows 10/11
- Node.js 18+ (for TypeScript/extension tests)
- PowerShell 5.1+ (the helpers are written for Windows PowerShell)
- Arduino IDE 2.3.x for manual end-to-end testing
- .NET Framework 4.x (`csc.exe`) only if you build the optional WMIC shim

## Build and test

```powershell
npm install
npm run compile
npm test
npm run package
```

`npm test` runs three self-contained suites:

| Suite | File | What it covers |
|---|---|---|
| Smoke | `test/smoke-test.js` | Activation, status bar, settings pass-through, launcher arguments, no `workbench.action.quit` |
| Result | `test/result-test.js` | Success / failure result notifications and result-file consumption |
| Live spawn | `test/live-spawn-test.js` | Real `launch-helper.ps1` → dummy PowerShell helper → ready file |

The tests use a fake Arduino IDE installation, fake user profile and fake
`LOCALAPPDATA` created by `test/helpers.js` under `_test/`. They do not touch the
real IDE, real profile or real libraries.

## Packaging

`scripts/package.ps1` compiles TypeScript and builds the VSIX without
`@vscode/vsce`. A VSIX is a zip containing:

```
extension.vsixmanifest
[Content_Types].xml
extension/package.json
extension/out/extension.js
extension/resources/launch-helper.ps1
extension/resources/update-libs.ps1
extension/README.md
extension/LICENSE
```

`scripts/install.ps1` copies the VSIX to
`%USERPROFILE%\.arduinoIDE\plugins\` and unpacks it to
`%USERPROFILE%\.arduinoIDE\deployedPlugins\<name>-<version>\`.

## WMIC compatibility layer

```powershell
npm run build:wmic
# or
.\wmic-compat\build.ps1

# validate the shim
.\wmic-compat\test.ps1
```

The build uses the .NET Framework C# compiler and produces
`wmic-compat/dist/wmic.exe` (ignored by git). To install for the current user:

```powershell
.\wmic-compat\install.ps1 -AddToUserPath
```

Do not commit `wmic-compat/dist/wmic.exe`; attach it to a GitHub release or let
users build it.

## Path independence

The extension is expected to run inside Arduino IDE, so it derives the
installation directory from `vscode.env.appRoot` / `process.execPath`. The CLI is
`<appRoot>/lib/backend/resources/arduino-cli.exe`; the config is always
`<home>/.arduinoIDE/arduino-cli.yaml`. All paths are passed to the helper as
parameters. There are no user-specific absolute paths in the source, tests or
documentation.

## Release checklist

1. Update `version` in `package.json` and the version in any release notes.
2. Update this repo's changelog/release notes.
3. `npm install` and `npm test`.
4. `npm run package`; verify the generated `.vsix` size and contents.
5. Install and manually test on a Windows machine with Arduino IDE 2.3.x:
   - plugin loads and status bar appears;
   - `更新库` closes, updates and reopens the IDE;
   - result notification appears after reopen;
   - WMIC compat is optional and separately verified.
6. Tag the release and attach the `.vsix` (and optionally a built `wmic.exe`).
7. Mention known limitations and the Windows-only scope.

## Code style

- TypeScript: strict mode disabled for small extension size, but keep types
  explicit on public boundaries.
- PowerShell: Windows PowerShell 5.1 compatible (`Add-Type`, no PS7-only
  operators); ASCII-only scripts to avoid code-page issues.
- Keep the helper and launcher logs detailed; the user may not have a debugger.
