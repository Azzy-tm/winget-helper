# winget-helper

An interactive PowerShell menu for managing Windows app updates and pins with [winget](https://learn.microsoft.com/windows/package-manager/winget/).

![winget-helper menu](docs/menu.png)

## Features

- **Check for updates** lists upgradable packages. If any are found, it asks once whether to update all of them. If you decline, it asks whether to quit (Enter = quit) or go back to the menu.
- **Update all** asks once, then upgrades each package one by one. Apps on the exception list are skipped.
- **Update a specific program** searches by name or takes a full package ID.
- **Progress bar** stays on the bottom row of the window during updates and shows total progress, the current package (n/m) and live download speed. Winget's text output scrolls above it.
- **Pin list** lets you view, add and remove pinned packages so they are skipped by "update all".
- **Exception list** is for apps that update themselves or must be updated by hand (Microsoft Edge and Epic Games Launcher by default). They are skipped, and a notice shows the saved note. Add or remove apps from the menu.
- **Session log** shows what was updated this session and whether it succeeded, was skipped or failed.
- **Works with non-English winget.** The update list is found by its separator line instead of English column names.
- **Fallback upgrade** is offered if a table is shown but cannot be read. It runs `winget upgrade --all` (exception list ignored) and lets you accept agreements automatically or one by one.
- **"Not applicable" upgrades** (some apps, such as Hytale, list an update but refuse `winget upgrade`) are not counted as failures. The script offers to run `winget install` for them instead, so the installer's own prompts are visible. If you decline, or the install fails, it offers to add the app to the exception list.
- **Errors keep the window open.** Uncaught errors show the message, location and stack trace and wait for Enter.
- **Hidden test mode.** Type `test` at the menu prompt to run four fake packages through the real progress bar and result handling. Nothing is installed and the exception list is not changed.
- The screen clears between actions, except right after an update.

## Requirements

- Windows 10/11 with winget (App Installer from the Microsoft Store)
- PowerShell 5.1 or newer
- winget 1.9+ for the pin commands

## Usage

```powershell
powershell -ExecutionPolicy Bypass -Scope Process -File .\winget-helper.ps1
```

## Menu

| Key | Action |
|-----|--------|
| 1 | Check for updates (offers to update all if any are found) |
| 2 | Update all |
| 3 | Update a specific program |
| 4 | View pin list |
| 5 | Add to pin list |
| 6 | Remove from pin list |
| 7 | View updates run this session |
| 8 | View exception list |
| 9 | Add to exception list |
| 10 | Remove from exception list |
| 0 | Exit |
| test | Hidden test mode with fake packages |

## Test mode

Type `test` at the menu prompt. Four fake packages are "updated":

| Package | What it simulates |
|---------|-------------------|
| `Test.WithSizes` | A download that prints "x MB / y MB" lines (speed and percentage from winget's output), then a successful install |
| `Test.NoSizes` | A download without size lines (speed measured from the growth of `%TEMP%\WinGet`), then a successful install |
| `Test.NotApplicable` | Exit code `-1978335189` ("not applicable"). Tests the `winget install` offer and the exception list offer |
| `Test.Fail` | A failed install (exit code 1) |

The `winget install` step is only printed, and nothing is added to the exception list in test mode. Use option 7 afterwards to check the session log.

## Troubleshooting

- **The window closes immediately with no message.** Run the script from an open PowerShell or Windows Terminal window instead of double-clicking it, or use a `run.cmd` that ends with `pause`. Errors that happen before the script starts (execution policy, parse errors) cannot be caught by the script itself.
- **"Running scripts is disabled on this system".** Check `Get-ExecutionPolicy -List`. If every scope is `Undefined`, Windows uses its default (Restricted). Fix it for your user with `Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser`, or use the `-ExecutionPolicy Bypass` command in Usage for a single run. A value in `MachinePolicy` or `UserPolicy` comes from Group Policy and cannot be changed from PowerShell.
- **The file is blocked.** Run `Unblock-File .\winget-helper.ps1`.
- **"No applicable upgrade found".** Winget lists an update but the new installer does not apply to the installed copy (for example, a different install scope or installer type). The script treats this as skipped and offers `winget install`. Apps that must be updated by hand can be added to the exception list with a note.

## Notes

- Updating all accepts every package license agreement automatically (`--accept-package-agreements`). A notice is shown before you confirm.
- Update detection reads winget's table output. It finds the table by the dashed separator line and reads the second column as the package ID, so it does not depend on the language of winget's headers.
- The fallback upgrade (`winget upgrade --all`) has no progress bar and ignores the exception list.
- Download speed uses winget's "x MB / y MB" lines when they are printed. Otherwise it is measured from the growth of winget's download folder (`%TEMP%\WinGet`). During the install phase the speed shows `--`. Without size lines from winget, the percentage only moves as each package finishes.
- The exception list is saved inside `winget-helper.ps1` between the `BEGIN EXCEPTIONS` and `END EXCEPTIONS` lines. Run the script with `-File` and keep it writable. See the comments in the script before editing.

## Changelog

- Added a hidden test mode (type `test` at the menu) with fake packages.
- When a "not applicable" upgrade is declined or its install fails, the script offers to add the app to the exception list.
- Errors now keep the window open and show the message, location and stack trace.
- Update detection no longer depends on English column names, and handles tables with single-space column gaps.
- Added a fallback `winget upgrade --all` (automatic or manual agreements) if the update table cannot be read.
- Added a bottom-row progress bar with package count, total progress and live download speed for "Update all" and "Update a specific program".
- Upgrades that return "not applicable" are skipped, logged as SKIPPED, and can be run with `winget install` instead.
- Added an exception list for self-updating apps, managed from the menu and stored in the script.
- Added a session log of updates (option 7).
- Update all now upgrades by package ID and shows winget's exit code on failure.
- The screen now clears between actions, except after an update.
- Update prompts are now consolidated into a single confirmation.
- "Check for updates" starts updating on accept. If you decline, it offers to quit (Enter = quit) or return to the menu.
- No update prompt is shown when nothing is upgradable.

## License

MIT. See [LICENSE](LICENSE).
