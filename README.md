# winget-helper

An interactive PowerShell menu for managing Windows app updates and pins with [winget](https://learn.microsoft.com/windows/package-manager/winget/).

![winget-helper menu](docs/menu.png)

## Features

- **Check for updates** lists upgradable packages. If any are found, it asks once whether to update all of them. If you decline, it asks whether to quit (Enter = quit) or go back to the menu.
- **Update all** asks once, then upgrades each package one by one. Apps on the exception list are skipped.
- **Update a specific program** searches by name or takes a full package ID.
- **Progress bar** stays on the bottom row of the window during updates. It shows overall progress, the package (n/m), the current stage (`Downloading 63%`, `Installing`), live download speed, disk write speed, elapsed time and a spinner. Winget's text output scrolls above it. See [How progress is measured](#how-progress-is-measured).
- **Download sizes are looked up first.** Before an update starts, the script asks the download server how big each installer is, so big packages take a bigger share of the overall bar.
- **Pin list** lets you view, add and remove pinned packages so they are skipped by "update all".
- **Exception list** is for apps that update themselves or must be updated by hand (Microsoft Edge and Epic Games Launcher by default). They are skipped, and a notice shows the saved note. Add or remove apps from the menu.
- **Session log** shows what was updated this session and whether it succeeded, was skipped or failed.
- **Works with non-English winget.** The update list is found by its separator line instead of English column names.
- **Fallback upgrade** is offered if a table is shown but cannot be read. It runs `winget upgrade --all` (exception list ignored) and lets you accept agreements automatically or one by one.
- **"Not applicable" upgrades** (some apps, such as Hytale, list an update but refuse `winget upgrade`) are not counted as failures. The script offers to run `winget install` for them instead, so the installer's own prompts are visible. If you decline, or the install fails, it offers to add the app to the exception list.
- **Errors keep the window open.** Uncaught errors show the message, location and stack trace and wait for Enter.
- **Debug log.** Every update run writes `%LOCALAPPDATA%\winget-helper\debug.log` with the size lookups, stage changes and any error in the progress code.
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

## How progress is measured

Winget prints no progress when a script captures its output (only text lines such as "Downloading ..." and "Successfully verified installer hash"). The bar is therefore built from other signals:

| Phase | Share of a package | Signal |
|-------|--------------------|--------|
| Preparing | about 0-3% | Time only, until winget prints the download link |
| Download | up to 70% | Network bytes received since the download link appeared, against the installer size from the server |
| Install | 70-97% | Elapsed time against the install time remembered from earlier runs (a guess from the installer size the first time) |
| Done | 100% | Winget exited |

Across packages, each package's share of the bar is its download size plus a fixed part for installing. The shown value glides toward its target, so it does not jump when a package finishes early or late.

Limits to know about:

- `Speed` and the download progress use the system-wide network counter, so other heavy downloads or streams running at the same time can push the bar ahead.
- `Disk write` is the system-wide disk write rate, so it includes other programs.
- The installer size comes from the first installer link that `winget show` prints. If a link has no file extension (.exe, .msi, .msix, .zip and similar), the size shows as unknown and the download part rises slowly instead of following the file.
- The first run of a package estimates the install time, and the bar may stall or finish early. The real time is saved to `%LOCALAPPDATA%\winget-helper\install-times.txt` and used next time.
- Packages that do not download anything ("not applicable" or failed upgrades) finish at once and move the bar by their share.

## Test mode

Type `test` at the menu prompt. Four fake packages are "updated":

| Package | What it simulates |
|---------|-------------------|
| `Test.Small` | A 5 MB download (1 MB per second) and a 6 second install, with no progress lines from winget |
| `Test.Large` | A 20 MB download (2 MB per second) and a 10 second install |
| `Test.NotApplicable` | Exit code `-1978335189` ("not applicable"). Tests the `winget install` offer and the exception list offer |
| `Test.Fail` | A failed install (exit code 1) |

The fake downloads write a file in `%TEMP%\WinGet`, and test mode reads that file for the download part of the bar, because the network counter cannot be faked. Real runs use the network counter. The `winget install` step is only printed, and nothing is added to the exception list in test mode. Use option 7 afterwards to check the session log.

## Troubleshooting

- **The window closes immediately with no message.** Run the script from an open PowerShell or Windows Terminal window instead of double-clicking it, or use a `run.cmd` that ends with `pause`. Errors that happen before the script starts (execution policy, parse errors) cannot be caught by the script itself.
- **"Running scripts is disabled on this system".** Check `Get-ExecutionPolicy -List`. If every scope is `Undefined`, Windows uses its default (Restricted). Fix it for your user with `Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser`, or use the `-ExecutionPolicy Bypass` command in Usage for a single run. A value in `MachinePolicy` or `UserPolicy` comes from Group Policy and cannot be changed from PowerShell.
- **The file is blocked.** Run `Unblock-File .\winget-helper.ps1`.
- **"No applicable upgrade found".** Winget lists an update but the new installer does not apply to the installed copy (for example, a different install scope or installer type). The script treats this as skipped and offers `winget install`. Apps that must be updated by hand can be added to the exception list with a note.
- **The progress bar stalls or looks wrong.** Open `%LOCALAPPDATA%\winget-helper\debug.log` (rewritten on every update run). It shows the installer size that was found, when each phase started and a status line every 5 seconds. Any error inside the progress code is logged there instead of stopping the update.

## Notes

- Updating all accepts every package license agreement automatically (`--accept-package-agreements`). A notice is shown before you confirm.
- Update detection reads winget's table output. It finds the table by the dashed separator line and reads the second column as the package ID, so it does not depend on the language of winget's headers.
- The fallback upgrade (`winget upgrade --all`) has no progress bar and ignores the exception list.
- The size lookup runs `winget show` and a web request per package before the update starts, which takes a few seconds per package. The script also reads two Windows performance counters through `Get-CimInstance` (network received bytes and disk written bytes), which need no admin rights.
- The exception list is saved inside `winget-helper.ps1` between the `BEGIN EXCEPTIONS` and `END EXCEPTIONS` lines. Run the script with `-File` and keep it writable. See the comments in the script before editing.

## Changelog

- Rebuilt the progress bar: it now works without any progress output from winget. Download progress comes from the network counter and the installer size, install progress from remembered install times, and the shown value glides instead of jumping.
- Added the stage, a spinner and elapsed time to the bar, plus a disk write speed.
- The overall bar weights each package by its download size, looked up before the update starts.
- Added a debug log (`%LOCALAPPDATA%\winget-helper\debug.log`) and a remembered install time per package.
- Fixed an error at the end of an install when winget removed its temp folder while the script was reading it.
- Test mode now has `Test.Small` and `Test.Large`, which behave like real winget with captured output.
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
