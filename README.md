# winget-helper

An interactive PowerShell menu for managing Windows app updates and pins with [winget](https://learn.microsoft.com/windows/package-manager/winget/).

![winget-helper menu](docs/menu.png)

## Features

- **Check for updates** lists upgradable packages. If any are found, it asks once whether to update all of them. If you decline, it asks whether to quit (Enter = quit) or go back to the menu.
- **Update all** asks once, then runs `winget upgrade --all`.
- **Update a specific program** searches by name or takes a full package ID.
- **Pin list** lets you view, add and remove pinned packages so they are skipped by "update all".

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
| 0 | Exit |

## Notes

- Updating all accepts every package license agreement automatically (`--accept-package-agreements`). A notice is shown before you confirm.
- Update detection reads winget's table output and ignores the "N upgrades available." footer, so it may need tweaking on non-English winget.

## Changelog

- Update prompts are now consolidated into a single confirmation.
- "Check for updates" starts updating on accept. If you decline, it offers to quit (Enter = quit) or return to the menu.
- No update prompt is shown when nothing is upgradable.

## License

MIT. See [LICENSE](LICENSE).
