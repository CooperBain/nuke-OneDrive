<#
.SYNOPSIS
    Detects OneDrive on a Windows PC. -Uninstall removes the program for all users. -Nuke removes
    the program and everything it leaves behind.

.DESCRIPTION
    Single file with no modules or downloads. Runs on Windows PowerShell 5.1, as an admin or as
    SYSTEM (RMM, Intune). Relaunches itself in 64-bit PowerShell if started in 32-bit.

    With no arguments it only detects and changes nothing. Leftovers are counted, but only listed
    with -Verbose.

    -Uninstall closes OneDrive, runs Microsoft's own uninstallers and removes the Store package.
    The script itself deletes no folders, registry keys, shortcuts, tasks or services. A per-user
    install can only be uninstalled while that user is signed in. Otherwise it is left alone and
    reported.

    -Nuke does the same, then deletes every leftover, including installs of users who are not
    signed in.

    Both start without asking, scan again to confirm, and never restart the PC.

    It looks for:
      - Per-machine installs, per-user installs in every profile, and Store (Appx) packages
      - Leftovers: tasks, services, startup entries, registry keys, folders, shortcuts, and the
        Default profile entry that installs OneDrive for new users

    USER FILES ARE NEVER DELETED, even by -Nuke. The synced folders (C:\Users\<name>\OneDrive...)
    stay. Before removing, run with no arguments and check the warnings for:
      - Cloud-only files: they cannot be opened from the PC once OneDrive is gone. They are
        still available on the OneDrive website.
      - Desktop/Documents/Pictures redirected into OneDrive: they keep working from the same
        folder, but are no longer backed up.

    Left alone: C:\Windows\...\OneDriveSetup.exe (a protected Windows file, not an install) and
    any OneDrive group policy settings.

.PARAMETER Uninstall
    Uninstall OneDrive for all users and keep the leftover files, folders and registry keys.
    Needs admin. Add -WhatIf to preview.

.PARAMETER Nuke
    Uninstall OneDrive for all users and delete all leftovers. Needs admin. Add -WhatIf to preview.

.PARAMETER BlockReinstall
    Use with -Uninstall or -Nuke. Also sets the Windows policy that stops OneDrive being used
    for file storage (DisableFileSyncNGSC = 1).

.PARAMETER Verbose
    When detecting, list the leftovers as well as the installs.

.OUTPUTS
    One object per install found, plus one per leftover with -Verbose.
    With -Uninstall or -Nuke: one per item that could not be removed.

    Exit codes:
      0     Detect: no install found.   Uninstall/Nuke: everything it targets was removed.
      1     Detect: OneDrive is installed.
      2     Error, or some items could not be removed.
      3010  Uninstall/Nuke: some files are in use. Restart, then run the script again.

.EXAMPLE
    .\Nuke-OneDrive.ps1

.EXAMPLE
    .\Nuke-OneDrive.ps1 -Verbose

.EXAMPLE
    .\Nuke-OneDrive.ps1 -Uninstall

.EXAMPLE
    .\Nuke-OneDrive.ps1 -Nuke -WhatIf

.EXAMPLE
    .\Nuke-OneDrive.ps1 -Nuke -BlockReinstall
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$Uninstall,
    [switch]$Nuke,
    [switch]$BlockReinstall
)

$ErrorActionPreference = 'Stop'

# -Verbose only controls our own output, so stop built-in cmdlets from printing verbose messages
$ShowLeftovers     = $VerbosePreference -ne 'SilentlyContinue'
$VerbosePreference = 'SilentlyContinue'

# 32-bit PowerShell (e.g. Intune's default) sees redirected folders and registry, so go 64-bit.
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    if (-not $PSCommandPath) {
        # Run straight from the web, so there is no file to relaunch
        Write-Host 'RESULT: ERROR - Run this from 64-bit PowerShell. exit=2'
        exit 2
    }
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
    if ($Uninstall)        { $argList += '-Uninstall' }
    if ($Nuke)             { $argList += '-Nuke' }
    if ($BlockReinstall)   { $argList += '-BlockReinstall' }
    if ($WhatIfPreference) { $argList += '-WhatIf' }
    if ($ShowLeftovers)    { $argList += '-Verbose' }
    & "$env:SystemRoot\sysnative\WindowsPowerShell\v1.0\powershell.exe" @argList
    exit $LASTEXITCODE
}

# Load these now with -WhatIf off, or each one fills the preview with "Set Alias" lines
$dryRun = $WhatIfPreference
$WhatIfPreference = $false
Import-Module CimCmdlets, ScheduledTasks, Appx, Dism -ErrorAction SilentlyContinue
$WhatIfPreference = $dryRun

$script:Cmdlet  = $PSCmdlet
$script:LogFile = $null
$script:Mounted = @()
$script:Uninstalled = @()   # users whose uninstaller has been run
$identity       = [Security.Principal.WindowsIdentity]::GetCurrent()
$CurrentSid     = $identity.User.Value
$IsAdmin        = ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$HKLM           = 'Registry::HKEY_LOCAL_MACHINE'
$HKU            = 'Registry::HKEY_USERS'
$ServiceNames   = 'FileSyncHelper', 'OneDrive Updater Service'
$ProcessNames   = 'OneDrive', 'OneDriveSetup', 'OneDriveStandaloneUpdater', 'OneDrive.Sync.Service',
                  'FileCoAuth', 'FileSyncHelper', 'Microsoft.SharePoint'
$AppxNames      = 'Microsoft.OneDriveSync', 'microsoft.microsoftskydrive'

#region Helpers
function Write-Log {
    # Console + log file. Never writes to the pipeline.
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    Write-Host $line
    if ($script:LogFile) { Add-Content -LiteralPath $script:LogFile -Value $line -ErrorAction SilentlyContinue }
}

function Get-RegValue {
    # Raw value (environment variables not expanded), or $null. Name '' is the default value.
    param([string]$Key, [string]$Name)
    $k = Get-Item -LiteralPath $Key -ErrorAction SilentlyContinue
    if ($k) { $k.GetValue($Name, $null, 'DoNotExpandEnvironmentNames') }
}

function Get-SubKeyNames {
    param([string]$Key)
    $k = Get-Item -LiteralPath $Key -ErrorAction SilentlyContinue
    if ($k) { $k.GetSubKeyNames() }
}

function New-Finding {
    # Kind says what the item is, and therefore how Remove-Finding deletes it.
    param([string]$Category, [string]$Kind, [string]$Item, [string]$User, [string]$Location,
          [string]$Name, [string]$Version, [string]$Uninstall, [string]$Sid)
    [pscustomobject]@{
        ComputerName = $env:COMPUTERNAME
        Category     = $Category      # Install or Leftover
        Item         = $Item
        User         = $User
        Version      = $Version
        Location     = $Location
        Name         = $Name
        Kind         = $Kind
        Uninstall    = $Uninstall
        Sid          = $Sid
    }
}
#endregion

#region User profiles
function Mount-Hive {
    param([string]$Name, [string]$File)
    if (Test-Path -LiteralPath "$HKU\$Name") { return $Name }
    if (-not $IsAdmin -or -not (Test-Path -LiteralPath $File)) { return $null }
    $mount = "NukeOD_$Name"
    $null = & cmd.exe /d /c "reg.exe load `"HKU\$mount`" `"$File`" >nul 2>nul"
    if ($LASTEXITCODE -ne 0) { return $null }
    $script:Mounted += $mount
    $mount
}

function Dismount-Hives {
    foreach ($m in $script:Mounted) {
        $done = $false
        for ($i = 0; $i -lt 5 -and -not $done; $i++) {
            [gc]::Collect(); [gc]::WaitForPendingFinalizers()   # release our own registry handles
            $null = & cmd.exe /d /c "reg.exe unload `"HKU\$m`" >nul 2>nul"
            $done = $LASTEXITCODE -eq 0
            if (-not $done) { Start-Sleep -Seconds 1 }
        }
        if (-not $done) { Write-Log "Could not unload registry hive HKU\$m. It clears at the next restart." WARN }
    }
    $script:Mounted = @()
}

function Get-Profiles {
    # Every real user profile (local, domain, Entra ID) plus Default, with registry hives loaded.
    $list = "$HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList"
    $all  = @(Get-SubKeyNames $list | Where-Object { $_ -match '^S-1-(5-21|12-1)-[\d-]+$' } | ForEach-Object {
        [pscustomobject]@{ Sid = $_; Path = Get-RegValue "$list\$_" 'ProfileImagePath' }
    })
    $all += [pscustomobject]@{ Sid = 'Default'; Path = Get-RegValue $list 'Default' }

    foreach ($p in $all) {
        if (-not $p.Path) { continue }
        $path = [Environment]::ExpandEnvironmentVariables($p.Path)
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $hive    = Mount-Hive $p.Sid "$path\NTUSER.DAT"
        $classes = Mount-Hive "$($p.Sid)_Classes" "$path\AppData\Local\Microsoft\Windows\UsrClass.dat"
        if (-not $hive) { Write-Log "Could not read the registry for $path. Only its files will be checked." WARN }
        [pscustomobject]@{
            Sid     = $p.Sid
            User    = Split-Path $path -Leaf
            Path    = $path
            Reg     = $(if ($hive)    { "$HKU\$hive" })
            Classes = $(if ($classes) { "$HKU\$classes" })
        }
    }
}

function Get-CloudOnlyCount {
    # Counts files whose content is not on disk. Reads attributes only, so nothing is downloaded.
    param([string]$Folder)
    $count = 0
    $stack = New-Object System.Collections.Stack
    $stack.Push($Folder)
    while ($stack.Count) {
        try { $entries = (New-Object IO.DirectoryInfo $stack.Pop()).GetFileSystemInfos() } catch { continue }
        foreach ($e in $entries) {
            $attr = [int]$e.Attributes
            if ($attr -band 0x10) {
                # Do not follow junctions or symlinks out of the folder
                if (($attr -band 0x400) -and (Get-Item -LiteralPath $e.FullName -Force -ErrorAction SilentlyContinue).LinkType) { continue }
                $stack.Push($e.FullName)
            }
            elseif ($attr -band 0x401000) { $count++ }   # RECALL_ON_DATA_ACCESS or OFFLINE
        }
    }
    $count
}

function Show-UserDataWarnings {
    # Warns about anything users will notice. Returns the synced folder paths.
    param($Profiles)
    foreach ($p in $Profiles) {
        if (-not $p.Reg) { continue }
        $accounts = "$($p.Reg)\Software\Microsoft\OneDrive\Accounts"
        $folders  = @(Get-SubKeyNames $accounts | ForEach-Object { Get-RegValue "$accounts\$_" 'UserFolder' } |
                      Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique)
        foreach ($f in $folders) {
            $f
            $n = Get-CloudOnlyCount $f
            Write-Log "$($p.User): synced folder '$f' (kept), $n cloud-only file(s)" $(if ($n) { 'WARN' } else { 'INFO' })
        }
        $shell = "$($p.Reg)\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"
        foreach ($name in 'Desktop', 'Personal', 'My Pictures') {
            $target = Get-RegValue $shell $name
            if ($target -match 'OneDrive') { Write-Log "$($p.User): '$name' is redirected to '$target'" WARN }
        }
    }
}
#endregion

#region Detection
function Get-MachineFindings {
    foreach ($soft in "$HKLM\SOFTWARE", "$HKLM\SOFTWARE\WOW6432Node") {
        $key = "$soft\Microsoft\Windows\CurrentVersion\Uninstall\OneDriveSetup.exe"
        if (Test-Path -LiteralPath $key) {
            New-Finding Install RegKey 'Per-machine install (registered)' 'All users' $key '' (Get-RegValue $key 'DisplayVersion') (Get-RegValue $key 'UninstallString')
        }
        if (Test-Path -LiteralPath "$soft\Microsoft\OneDrive") {
            New-Finding Leftover RegKey 'Machine settings' 'All users' "$soft\Microsoft\OneDrive"
        }
        $run = "$soft\Microsoft\Windows\CurrentVersion\Run"
        foreach ($v in 'OneDrive', 'OneDriveSetup') {
            if ($null -ne (Get-RegValue $run $v)) { New-Finding Leftover RegValue 'Startup entry' 'All users' $run $v }
        }
        $overlay = "$soft\Microsoft\Windows\CurrentVersion\Explorer\ShellIconOverlayIdentifiers"
        Get-SubKeyNames $overlay | Where-Object { $_ -match '^\s*OneDrive\d+$' } | ForEach-Object {
            New-Finding Leftover RegKey 'Explorer icon overlay' 'All users' "$overlay\$_"
        }
    }

    $sync = "$HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\SyncRootManager"
    Get-SubKeyNames $sync | Where-Object { $_ -like 'OneDrive!*' } | ForEach-Object {
        New-Finding Leftover RegKey 'Sync folder registration' 'All users' "$sync\$_"
    }

    foreach ($dir in "$env:ProgramFiles\Microsoft OneDrive", "${env:ProgramFiles(x86)}\Microsoft OneDrive") {
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        $exe = Get-Item -LiteralPath "$dir\OneDrive.exe" -ErrorAction SilentlyContinue
        if ($exe) { New-Finding Install Folder 'Per-machine install' 'All users' $dir '' $exe.VersionInfo.ProductVersion }
        else      { New-Finding Leftover Folder 'Program folder' 'All users' $dir }
    }
    foreach ($dir in "$env:ProgramData\Microsoft OneDrive", "$env:SystemDrive\OneDriveTemp") {
        if (Test-Path -LiteralPath $dir) { New-Finding Leftover Folder 'Data folder' 'All users' $dir }
    }
    $lnk = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\OneDrive.lnk"
    if (Test-Path -LiteralPath $lnk) { New-Finding Leftover File 'Start menu shortcut' 'All users' $lnk }

    Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like 'OneDrive*' } | ForEach-Object {
        New-Finding Leftover Task 'Scheduled task' '' $_.TaskPath $_.TaskName
    }
    Get-Service -Name $ServiceNames -ErrorAction SilentlyContinue | ForEach-Object {
        New-Finding Leftover Service 'Service' 'All users' '' $_.Name
    }

    try {
        foreach ($n in $AppxNames) {
            $splat = @{ Name = $n }
            if ($IsAdmin) { $splat.AllUsers = $true }
            Get-AppxPackage @splat | ForEach-Object {
                New-Finding Install Appx 'Store package' $(if ($IsAdmin) { 'All users' } else { $env:USERNAME }) $_.InstallLocation $_.PackageFullName $_.Version
            }
        }
        if ($IsAdmin) {
            Get-AppxProvisionedPackage -Online | Where-Object { $_.DisplayName -in $AppxNames } | ForEach-Object {
                New-Finding Leftover Provisioned 'Store package for new users' 'All users' '' $_.PackageName $_.Version
            }
        }
    } catch { Write-Log "Could not check Store packages: $($_.Exception.Message)" WARN }
}

function Get-ProfileFindings {
    param($Profile_)
    $u = $Profile_.User; $sid = $Profile_.Sid; $reg = $Profile_.Reg

    $uninstKey = "$reg\Software\Microsoft\Windows\CurrentVersion\Uninstall\OneDriveSetup.exe"
    $uninst    = $(if ($reg) { Get-RegValue $uninstKey 'UninstallString' })

    $dir = "$($Profile_.Path)\AppData\Local\Microsoft\OneDrive"
    if (Test-Path -LiteralPath $dir) {
        $exe = Get-Item -LiteralPath "$dir\OneDrive.exe" -ErrorAction SilentlyContinue
        if ($exe) { New-Finding Install Folder 'Per-user install' $u $dir '' $exe.VersionInfo.ProductVersion $uninst $sid }
        else      { New-Finding Leftover Folder 'Settings and logs folder' $u $dir }
    }
    $lnk = "$($Profile_.Path)\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\OneDrive.lnk"
    if (Test-Path -LiteralPath $lnk) { New-Finding Leftover File 'Start menu shortcut' $u $lnk }

    if (-not $reg) { return }

    if (Test-Path -LiteralPath $uninstKey) { New-Finding Leftover RegKey 'Per-user uninstall entry' $u $uninstKey }

    $run = "$reg\Software\Microsoft\Windows\CurrentVersion\Run"
    foreach ($v in 'OneDrive', 'OneDriveSetup') {
        if ($null -ne (Get-RegValue $run $v)) { New-Finding Leftover RegValue 'Startup entry' $u $run $v }
    }

    # Explorer sidebar entries: one for personal, one per work account (GUID differs per account)
    $ns = "$reg\Software\Microsoft\Windows\CurrentVersion\Explorer\Desktop\NameSpace"
    foreach ($guid in (Get-SubKeyNames $ns)) {
        if ((Get-RegValue "$ns\$guid" '') -notlike 'OneDrive*') { continue }
        # CLSID keys first: the NameSpace key is how we find them, so it must go last
        if ($Profile_.Classes) {
            foreach ($c in "$($Profile_.Classes)\CLSID\$guid", "$($Profile_.Classes)\WOW6432Node\CLSID\$guid") {
                if (Test-Path -LiteralPath $c) { New-Finding Leftover RegKey 'Explorer sidebar class' $u $c }
            }
        }
        New-Finding Leftover RegKey 'Explorer sidebar entry' $u "$ns\$guid"
    }

    # Keep the variables if a redirected folder (Desktop etc.) is defined through them
    $shell = Get-Item -LiteralPath "$reg\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders" -ErrorAction SilentlyContinue
    $inUse = $shell -and @($shell.GetValueNames() | Where-Object { $shell.GetValue($_, '', 'DoNotExpandEnvironmentNames') -match '%OneDrive' }).Count
    if (-not $inUse) {
        foreach ($v in 'OneDrive', 'OneDriveConsumer', 'OneDriveCommercial') {
            if ($null -ne (Get-RegValue "$reg\Environment" $v)) { New-Finding Leftover RegValue 'Environment variable' $u "$reg\Environment" $v }
        }
    }

    if (Test-Path -LiteralPath "$reg\Software\Microsoft\OneDrive") {
        New-Finding Leftover RegKey 'User settings' $u "$reg\Software\Microsoft\OneDrive"
    }
}

function Get-AllFindings {
    param($Profiles)
    Get-MachineFindings
    foreach ($p in $Profiles) { Get-ProfileFindings $p }
}
#endregion

#region Removal
function Wait-SetupExit {
    # OneDriveSetup can hand over to a second copy of itself, so wait for all of them.
    $limit = (Get-Date).AddMinutes(3)
    do { Start-Sleep -Seconds 2 } while ((Get-Process OneDriveSetup -ErrorAction SilentlyContinue) -and (Get-Date) -lt $limit)
}

function Stop-OneDrive {
    $procs = @(Get-Process -Name $ProcessNames -ErrorAction SilentlyContinue)
    if ($procs -and $script:Cmdlet.ShouldProcess(($procs.Name | Select-Object -Unique) -join ', ', 'Stop processes')) {
        $procs | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
    }
}

function Invoke-Uninstaller {
    param($Finding, [string[]]$LoggedOnSids)
    if ($Finding.Uninstall -notmatch '^\s*"?(?<exe>[^"]+?\.exe)"?\s*(?<args>.*)$') { return }
    $exe = $Matches.exe; $arguments = $Matches.args
    if (-not (Test-Path -LiteralPath $exe)) { Write-Log "Uninstaller for $($Finding.User) is missing: $exe" WARN; return }
    $isUser = [bool]$Finding.Sid

    # A per-user uninstaller only works as that user. It also sits in a folder the user can write
    # to, so it must never be run as SYSTEM or another admin.
    if ($isUser -and $Finding.Sid -ne $CurrentSid -and $Finding.Sid -notin $LoggedOnSids) {
        if ($Nuke) { Write-Log "$($Finding.User) is not signed in, so their OneDrive program and settings will be deleted directly." }
        else { Write-Log "$($Finding.User) is not signed in, so their OneDrive cannot be uninstalled. Run this again while they are signed in." WARN }
        return
    }
    if (-not $script:Cmdlet.ShouldProcess("$exe $arguments", "Run uninstaller for $($Finding.User)")) { return }
    Write-Log "Running uninstaller for $($Finding.User): $exe $arguments"
    try {
        if (-not $isUser -or $Finding.Sid -eq $CurrentSid) {
            $p = Start-Process -FilePath $exe -ArgumentList $arguments -PassThru
            if (-not $p.WaitForExit(300000)) { Write-Log 'Uninstaller still running after 5 minutes, carrying on.' WARN }
        }
        else {
            # Signed-in user: run it in their session with a one-off scheduled task
            $task = "NukeOneDrive-$([guid]::NewGuid())"
            try {
                $null = Register-ScheduledTask -TaskName $task `
                    -Action    (New-ScheduledTaskAction -Execute $exe -Argument $arguments) `
                    -Principal (New-ScheduledTaskPrincipal -UserId $Finding.Sid -LogonType Interactive) `
                    -Settings  (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries)
                Start-ScheduledTask -TaskName $task
                $limit = (Get-Date).AddMinutes(5)
                do { Start-Sleep -Seconds 2 } while ((Get-ScheduledTask -TaskName $task).State -eq 'Running' -and (Get-Date) -lt $limit)
            }
            finally { Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue }
        }
        Wait-SetupExit
        $script:Uninstalled += $Finding.User
    }
    catch { Write-Log "Uninstaller failed: $($_.Exception.Message)" WARN }
}

function Remove-Finding {
    param($Finding, [string[]]$SyncFolders)
    $target = (@($Finding.Location, $Finding.Name) | Where-Object { $_ }) -join ' -> '

    if ($Finding.Kind -eq 'Folder') {
        # Safety net: never delete a folder that holds a user's synced files
        $inside = $SyncFolders | Where-Object { "$_\".StartsWith("$($Finding.Location)\", [StringComparison]::OrdinalIgnoreCase) }
        if ($inside) { Write-Log "Skipped '$target' because it contains the synced folder '$inside'" WARN; return }
    }
    if (-not $script:Cmdlet.ShouldProcess($target, "Remove $($Finding.Item)")) { return }

    try {
        switch ($Finding.Kind) {
            # rd deletes junctions themselves and never follows them, unlike Remove-Item in 5.1
            'Folder'      { $null = & cmd.exe /d /c "rd /s /q `"$($Finding.Location)`" 2>nul" }
            'File'        { Remove-Item -LiteralPath $Finding.Location -Force }
            'RegKey'      { if (Test-Path -LiteralPath $Finding.Location) { Remove-Item -LiteralPath $Finding.Location -Recurse -Force } }
            'RegValue'    { Remove-ItemProperty -LiteralPath $Finding.Location -Name $Finding.Name -Force }
            'Task'        { Unregister-ScheduledTask -TaskPath $Finding.Location -TaskName $Finding.Name -Confirm:$false }
            'Service'     {
                Stop-Service -Name $Finding.Name -Force -ErrorAction SilentlyContinue
                $null = & sc.exe delete $Finding.Name
                if ($LASTEXITCODE -ne 0) { throw "sc.exe delete returned $LASTEXITCODE" }
            }
            'Appx'        { Remove-AppxPackage -Package $Finding.Name -AllUsers }
            'Provisioned' { $null = Remove-AppxProvisionedPackage -Online -PackageName $Finding.Name }
        }
        if ($Finding.Kind -eq 'Folder' -and (Test-Path -LiteralPath $Finding.Location)) {
            Write-Log "Files in use, not fully deleted: $target" WARN
        }
        else { Write-Log "Removed $($Finding.Item): $target" }
    }
    catch { Write-Log "Could not remove $($Finding.Item) '$target': $($_.Exception.Message)" WARN }
}
#endregion

#region Main
$exitCode = 2
$output   = @()
$removing = $Uninstall -or $Nuke
try {
    if ($Uninstall -and $Nuke) { throw 'Use either -Uninstall or -Nuke, not both.' }
    if ($BlockReinstall -and -not $removing) { throw '-BlockReinstall only works together with -Uninstall or -Nuke.' }
    if ($removing -and -not $IsAdmin -and -not $WhatIfPreference) { throw '-Uninstall and -Nuke need an elevated (Run as administrator) PowerShell window.' }
    if (-not $IsAdmin) { Write-Log 'Not running as admin: other users and some system items may be missed.' WARN }

    if ($removing -and -not $WhatIfPreference) {
        $logDir = "$env:ProgramData\Nuke-OneDrive"
        $null = New-Item -ItemType Directory -Path $logDir -Force
        $script:LogFile = "$logDir\Removal_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
    }

    $profiles    = @(Get-Profiles)
    $findings    = @(Get-AllFindings $profiles)
    $installs    = @($findings | Where-Object Category -eq 'Install')
    $syncFolders = @(Show-UserDataWarnings $profiles)
    foreach ($i in $installs) { Write-Log "Found $($i.Item) [$($i.User)] $($i.Version) $($i.Location)" }

    if (-not $removing) {
        $output   = $(if ($ShowLeftovers) { $findings } else { $installs })
        $exitCode = [int]($installs.Count -gt 0)
        Write-Log "RESULT: $(if ($installs) { 'INSTALLED' } else { 'NOT_INSTALLED' }) - $($installs.Count) install item(s), $($findings.Count - $installs.Count) leftover(s) exit=$exitCode"
        if (-not $ShowLeftovers -and $findings.Count -gt $installs.Count) { Write-Log 'Add -Verbose to list the leftovers.' }
    }
    else {
        $loggedOn = @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" | ForEach-Object {
            (Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid -WhatIf:$false -ErrorAction SilentlyContinue).Sid
        } | Select-Object -Unique)

        Stop-OneDrive
        foreach ($i in ($installs | Where-Object Uninstall)) { Invoke-Uninstaller $i $loggedOn }

        # -Nuke deletes everything still there. -Uninstall only removes Store packages, which have
        # no uninstaller of their own.
        if ($Nuke) { Stop-OneDrive }
        foreach ($f in @(Get-AllFindings $profiles)) {
            if ($Nuke -or $f.Kind -in 'Appx', 'Provisioned') { Remove-Finding $f $syncFolders }
        }

        if ($BlockReinstall) {
            $policy = "$HKLM\SOFTWARE\Policies\Microsoft\Windows\OneDrive"
            if ($script:Cmdlet.ShouldProcess($policy, 'Set DisableFileSyncNGSC = 1')) {
                if (-not (Test-Path -LiteralPath $policy)) { $null = New-Item -Path $policy -Force }
                Set-ItemProperty -LiteralPath $policy -Name DisableFileSyncNGSC -Value 1 -Type DWord
                Write-Log 'Set policy DisableFileSyncNGSC = 1'
            }
        }

        if ($WhatIfPreference) {
            $exitCode = 0
            Write-Log 'RESULT: WHATIF - nothing was changed exit=0'
        }
        else {
            $after  = @(Get-AllFindings $profiles)
            $output = @($after | Where-Object { $Nuke -or $_.Category -eq 'Install' -or $_.Kind -eq 'Provisioned' })
            foreach ($o in $output) { Write-Log "Still there: $($o.Item) [$($o.User)] $($o.Location) $($o.Name)" WARN }
            # Only folders left means files in use. For -Uninstall that is only true if the uninstaller
            # ran and unregistered itself.
            $notInUse = @($output | Where-Object {
                $_.Kind -ne 'Folder' -or ($Uninstall -and ($_.Uninstall -or $_.User -notin $script:Uninstalled))
            })
            if (-not $output) { $exitCode = 0; $status = 'REMOVED' }
            elseif (-not $notInUse) { $exitCode = 3010; $status = 'RESTART_NEEDED - files in use. Restart, then run the script again' }
            else { $exitCode = 2; $status = 'INCOMPLETE' }
            Write-Log "RESULT: $status - $($output.Count) item(s) not removed, $($after.Count - $output.Count) leftover(s) kept exit=$exitCode"
            Write-Log "Log: $script:LogFile"
        }
    }
}
catch {
    $exitCode = 2
    Write-Log "RESULT: ERROR - $($_.Exception.Message) exit=2" ERROR
}
finally { Dismount-Hives }

$output | Select-Object ComputerName, Category, Item, User, Version, Location, Name
exit $exitCode
#endregion
