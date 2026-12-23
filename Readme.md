# Nuke-OneDrive

Removes OneDrive for all users on a Windows PC. With `-Detect`, it only reports what is installed.
One file, no modules needed. Works from an admin PowerShell window, an RMM, or Intune (as SYSTEM).

> **Running it with no options removes OneDrive straight away, without asking.** Use `-Detect` to only check.

## Quick run

Paste into an **admin** PowerShell window on the PC. This downloads the script and **removes OneDrive**:

```powershell
powershell "irm https://raw.githubusercontent.com/CooperBain/nuke-OneDrive/main/Nuke-OneDrive.ps1 | iex"
```

To only check, without removing anything:

```powershell
powershell "& ([scriptblock]::Create((irm https://raw.githubusercontent.com/CooperBain/nuke-OneDrive/main/Nuke-OneDrive.ps1))) -Detect"
```

Any other option can be used in place of `-Detect`.

## Options

| Command | What it does |
|---|---|
| `.\Nuke-OneDrive.ps1` | Removes OneDrive for all users. Needs admin. |
| `.\Nuke-OneDrive.ps1 -WhatIf` | Shows what would be removed. Changes nothing. |
| `.\Nuke-OneDrive.ps1 -BlockReinstall` | Removes, and sets the policy that blocks OneDrive file sync. |
| `.\Nuke-OneDrive.ps1 -Detect` | Detect only. Lists installs and counts leftovers. Changes nothing. |
| `.\Nuke-OneDrive.ps1 -Detect -Verbose` | Detect only, and lists the leftovers too. |

If scripts are blocked: `powershell -ExecutionPolicy Bypass -File .\Nuke-OneDrive.ps1`

## Before you remove

User files are never deleted; the synced folders stay in place. Run `-Detect` first and check the warnings:

- **Cloud-only files** can't be opened from the PC after removal. They are still on the OneDrive
  website. Download them first ("Always keep on this device") if they are needed locally.
- **Changes that haven't synced** stay on the PC only. The script does not check sync status.
- **Redirected Desktop/Documents/Pictures** keep working from the same folder but are no longer backed up.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Remove: everything removed. Detect: not installed. |
| 1 | Detect: OneDrive is installed. |
| 2 | Error, or some items could not be removed. |
| 3010 | Files in use. Restart, then run the script again. |

Removals are logged to `C:\ProgramData\Nuke-OneDrive`. The PC is never restarted.

## Left in place

- `C:\Windows\System32\OneDriveSetup.exe` (or `SysWOW64`): a protected Windows file, not an install.
- Existing OneDrive group policy settings.

Office or Windows updates can bring OneDrive back. Use `-BlockReinstall` to stop it syncing if they do.
To undo that, delete `DisableFileSyncNGSC` from `HKLM\SOFTWARE\Policies\Microsoft\Windows\OneDrive`.
