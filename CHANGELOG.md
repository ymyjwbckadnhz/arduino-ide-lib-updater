# Changelog

## 1.0.0

Initial public release.

- Arduino IDE 2 status-bar command for one-click library updates.
- Close → `arduino-cli lib update-index` / `lib upgrade` (retry + timeout) → reopen flow.
- Hidden PowerShell launcher so the update helper survives IDE exit.
- `explorer.exe`-based relaunch, matching a normal desktop double-click and avoiding
  the IDE startup stall at `initialized_layout`.
- 60-second UI-ready watchdog with graceful close and a single retry; force-close is
  used only as a last resort when the IDE cannot be closed.
- Proxy pre-check, detailed logs and result notifications.
- Optional WMIC compatibility shim for Windows 11 24H2+ where `wmic.exe` is absent.
