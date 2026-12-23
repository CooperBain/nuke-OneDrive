# OneDrive-Removal

Finds every OneDrive install on a Windows PC and, with `-Remove`, removes OneDrive for all users.
One file, no modules or downloads: copy `OneDrive-Removal.ps1` to the PC and run it. Works from an
admin PowerShell window, an RMM, or Intune (as SYSTEM).

| Command | What it does |
|---|---|
| `.\OneDrive-Removal.ps1` | Detect only. Lists installs and counts leftovers. Changes nothing. |
| `.\OneDrive-Removal.ps1 -Verbose` | Detect only, and lists the leftovers too. |
| `.\OneDrive-Removal.ps1 -Remove -WhatIf` | Shows what would be removed. |
| `.\OneDrive-Removal.ps1 -Remove` | Removes OneDrive for all users. Needs admin. |
| `.\OneDrive-Removal.ps1 -Remove -BlockReinstall` | Also sets the policy that blocks OneDrive file sync. |

If scripts are blocked: `powershell -ExecutionPolicy Bypass -File .\OneDrive-Removal.ps1`

## Before you remove

User files are never deleted; the synced folders stay in place. Run detect first and check the warnings:

- **Cloud-only files** can't be opened from the PC after removal. They are still on the OneDrive
  website. Download them first ("Always keep on this device") if they are needed locally.
- **Changes that haven't synced** stay on the PC only. The script does not check sync status.
- **Redirected Desktop/Documents/Pictures** keep working from the same folder but are no longer backed up.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Detect: not installed. Remove: everything removed. |
| 1 | Detect: OneDrive is installed. |
| 2 | Error, or some items could not be removed. |
| 3010 | Files in use. Restart, then run `-Remove` again. |

`-Remove` logs to `C:\ProgramData\OneDrive-Removal`. The PC is never restarted.

## Left in place

- `C:\Windows\System32\OneDriveSetup.exe` (or `SysWOW64`): a protected Windows file, not an install.
- Existing OneDrive group policy settings.

Office or Windows updates can bring OneDrive back. Use `-BlockReinstall` to stop it syncing if they do.
To undo that, delete `DisableFileSyncNGSC` from `HKLM\SOFTWARE\Policies\Microsoft\Windows\OneDrive`.
