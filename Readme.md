# Nuke-OneDrive

Finds OneDrive on a Windows PC, and can uninstall it or remove every trace of it for all users.
One file, no modules needed. Works from an admin PowerShell window, an RMM, or Intune (as SYSTEM).

## Quick run

Paste into an **admin** PowerShell window on the PC.

**Detect** only, changes nothing:

```powershell
powershell "irm https://raw.githubusercontent.com/CooperBain/nuke-OneDrive/main/Nuke-OneDrive.ps1 | iex"
```

**Uninstall** OneDrive, keep leftover files, folders and registry keys:

```powershell
powershell "& ([scriptblock]::Create((irm https://raw.githubusercontent.com/CooperBain/nuke-OneDrive/main/Nuke-OneDrive.ps1))) -Uninstall"
```

**Nuke** OneDrive and all its leftovers:

```powershell
powershell "& ([scriptblock]::Create((irm https://raw.githubusercontent.com/CooperBain/nuke-OneDrive/main/Nuke-OneDrive.ps1))) -Nuke"
```

`-Uninstall` and `-Nuke` start straight away, without asking.

## Options

| Command | What it does |
|---|---|
| `.\Nuke-OneDrive.ps1` | Detect only. Lists installs and counts leftovers. Changes nothing. |
| `.\Nuke-OneDrive.ps1 -Verbose` | Detect only, and lists the leftovers too. |
| `.\Nuke-OneDrive.ps1 -Uninstall` | Uninstalls OneDrive for all users. Keeps the leftovers. Needs admin. |
| `.\Nuke-OneDrive.ps1 -Nuke` | Uninstalls OneDrive for all users and deletes the leftovers. Needs admin. |

Add to `-Uninstall` or `-Nuke`:

| Option | What it does |
|---|---|
| `-WhatIf` | Shows what would be removed. Changes nothing. |
| `-BlockReinstall` | Also sets the policy that blocks OneDrive file sync. |

If scripts are blocked: `powershell -ExecutionPolicy Bypass -File .\Nuke-OneDrive.ps1`

## Before you remove

User files are never deleted, even by `-Nuke`; the synced folders stay in place. `-Nuke` does delete
OneDrive's own settings, logs and temp folder (`C:\OneDriveTemp`). If unsynced files might matter, use
`-Uninstall`. Run detect first and check the warnings:

- **Cloud-only files** can't be opened from the PC after removal. They are still on the OneDrive
  website. Download them first ("Always keep on this device") if they are needed locally.
- **Changes that haven't synced** stay on the PC only. The script does not check sync status.
- **Redirected Desktop/Documents/Pictures** keep working from the same folder but are no longer backed up.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Detect: not installed. Uninstall/Nuke: everything it targets was removed. |
| 1 | Detect: OneDrive is installed. |
| 2 | Error, or some items could not be removed. |
| 3010 | Files in use. Restart, then run the script again. |

Removals are logged to `C:\ProgramData\Nuke-OneDrive`. The PC is never restarted.

## Left in place

By both:

- Synced folders and the files in them.
- `C:\Windows\System32\OneDriveSetup.exe` (or `SysWOW64`): a protected Windows file, not an install.
- Existing OneDrive group policy settings.

By `-Uninstall` only:

- Settings and log folders, registry keys, shortcuts, tasks and services, unless Microsoft's
  uninstaller removes them.
- Per-user installs of anyone not signed in. The script reports them and exits with 2. Run it again
  while they are signed in, or use `-Nuke`.
- The Windows setting that installs OneDrive for new users, if present.

New user accounts, Office or Windows updates can bring OneDrive back. Use `-BlockReinstall` to stop it syncing if they do.
To undo that, delete `DisableFileSyncNGSC` from `HKLM\SOFTWARE\Policies\Microsoft\Windows\OneDrive`.
