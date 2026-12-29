# Desktop Shortcut Cleaner, v1.1.0
# SPDX-License-Identifier: MIT
# Author: Ember Ash, an OpenAI Dot Assistant
# Run in Windows PowerShell 5.1 or later. Only application .lnk files are eligible.
[CmdletBinding()]
param(
    [ValidateSet('Install','Report','Clean','ListArchive','Restore','Uninstall','SelfTest')]
    [string]$Action = 'Report',
    [ValidateSet('Personal','Public','Both')]
    [string]$Scope = 'Personal',
    [string]$ArchiveId,
    [switch]$Unattended,
    [switch]$RestoreOnUninstall,
    [switch]$UninstallDialog,
    [string]$ExpectedUserSid
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
$isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$version = '1.1.0'
$winPS = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
function Get-Paths([string]$Which) {
    if ($Which -eq 'Public') {
        $desktop = [Environment]::GetFolderPath('CommonDesktopDirectory')
        $dataHome = Join-Path $env:ProgramFiles 'DesktopShortcutCleaner'
    } else {
        $desktop = [Environment]::GetFolderPath('DesktopDirectory')
        $dataHome = Join-Path $env:LOCALAPPDATA 'DesktopShortcutCleaner'
    }
    if ([string]::IsNullOrWhiteSpace($desktop) -or [string]::IsNullOrWhiteSpace($dataHome)) { throw 'Windows did not resolve a required folder.' }
    [pscustomobject]@{ Desktop = [IO.Path]::GetFullPath($desktop); Home = [IO.Path]::GetFullPath($dataHome); Scope = $Which }
}
function Assert-Leaf([string]$Value) {
    if ([string]::IsNullOrWhiteSpace($Value) -or [IO.Path]::GetFileName($Value) -cne $Value -or $Value -in @('.','..') -or $Value.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) { throw 'Expected a filename, not a path.' }
}
function Assert-SafeFolder([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force
    if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unsafe storage directory: $Path" }
}
function New-SafeFolder([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -ItemType Directory -Path $Path | Out-Null }
    Assert-SafeFolder $Path
}
function Get-Policy($Paths) {
    $file = Join-Path $Paths.Home 'allowlist.json'
    if (-not (Test-Path -LiteralPath $file)) { throw 'Not installed in this scope. Run Install first.' }
    $item = Get-Item -LiteralPath $file -Force
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unsafe protected-shortcuts configuration.' }
    $policy = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
    if ($null -eq $policy -or $null -eq $policy.PSObject.Properties['schema'] -or $policy.schema -ne 1 -or
        $null -eq $policy.PSObject.Properties['names'] -or $policy.names -isnot [Array]) { throw 'Invalid protected-shortcuts configuration. Expected schema 1 and a names array; no shortcuts were moved.' }
    foreach ($filename in $policy.names) {
        if ($filename -isnot [string]) { throw 'Invalid protected-shortcuts filename; no shortcuts were moved.' }
        Assert-Leaf $filename
        if ([IO.Path]::GetExtension($filename) -ine '.lnk') { throw 'Protected-shortcuts names must end in .lnk; no shortcuts were moved.' }
    }
    return $policy
}
function Write-Policy($Paths, $Policy) {
    $tmp = Join-Path $Paths.Home ([guid]::NewGuid().ToString() + '.tmp')
    [IO.File]::WriteAllText($tmp, ($Policy | ConvertTo-Json -Depth 4), [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $tmp -Destination (Join-Path $Paths.Home 'allowlist.json') -Force
}
function Get-EligibleShortcut($File, [string]$Which, $Shell) {
    if ($File.PSIsContainer -or $File.Extension -ine '.lnk') { return $null }
    if ($File.Attributes -band [IO.FileAttributes]::Offline) { return $null }
    # Cloud placeholders may be reparse points on a personal redirected Desktop.
    # Never follow a public reparse point or an explicit symbolic/hard link.
    if ($File.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        if ($Which -eq 'Public' -or $File.LinkType) { return $null }
    }
    try {
        $target = [string]$Shell.CreateShortcut($File.FullName).TargetPath
        $target = [Environment]::ExpandEnvironmentVariables($target)
        if ($target -notmatch '^[A-Za-z]:\\' -or [IO.Path]::GetExtension($target) -ine '.exe') { return $null }
        # Keep system launchers (including Explorer, scripts, URI and folder wrappers).
        $fullTarget = [IO.Path]::GetFullPath($target)
        if ($fullTarget.StartsWith(([IO.Path]::GetFullPath($env:SystemRoot).TrimEnd('\') + '\'), [StringComparison]::OrdinalIgnoreCase)) { return $null }
        return $fullTarget
    } catch { return $null }
}
function Get-Candidates($Paths, $Policy) {
    if (-not (Test-Path -LiteralPath $Paths.Desktop -PathType Container)) { return }
    if ($Paths.Scope -eq 'Public') { Assert-SafeFolder $Paths.Desktop }
    $shell = New-Object -ComObject WScript.Shell
    try {
        $protected = @($Policy.names)
        $items = @(Get-ChildItem -LiteralPath $Paths.Desktop -Force -File -Filter '*.lnk')
        foreach ($file in $items) {
            if ($protected -contains $file.Name) { continue }
            if ($file.DirectoryName -ine $Paths.Desktop) { continue }
            $target = Get-EligibleShortcut $file $Paths.Scope $shell
            if ($target) { [pscustomobject]@{Name=$file.Name; Source=$file.FullName; Target=$target; Scope=$Paths.Scope} }
        }
    } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell) }
}
function Write-Log($Paths, $Event) {
    $record = [ordered]@{utc=[DateTime]::UtcNow.ToString('o'); scope=$Paths.Scope; event=$Event.event; name=$Event.name; id=$Event.id}
    $line = $record | ConvertTo-Json -Compress
    Add-Content -LiteralPath (Join-Path $Paths.Home 'events.jsonl') -Value $line -Encoding UTF8
}
function Merge-IdenticalArchive($Paths, [string]$Id, $Entry) {
    $q = Join-Path $Paths.Home 'Quarantine'
    $new = Join-Path $q $Id
    try {
        Assert-SafeTree $new
        $source = Join-Path $new 'shortcut.lnk'
        $digest = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
        foreach ($prior in @(Get-ArchiveInventory $Paths | Where-Object {
            $_.ArchiveId -ne $Id -and $_.Name -ieq $Entry.Name -and $_.Target -ieq $Entry.Target
        })) {
            $priorFile = Join-Path $q "$($prior.ArchiveId)\shortcut.lnk"
            $stream = $null
            try {
                # Hold the surviving archive open without Delete or Write sharing until this finishes.
                $stream = [IO.File]::Open($priorFile,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
                $sha = [Security.Cryptography.SHA256]::Create()
                try { $priorDigest = [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','') }
                finally { $sha.Dispose() }
                if ($priorDigest -ne $digest) { continue }
                # Only delete the new duplicate, never either original Desktop path or an older archive.
                Assert-SafeTree $new
                if (@(Get-ChildItem -LiteralPath $new -Force).Count -ne 2) { throw 'Unexpected duplicate archive contents.' }
                if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne $digest) { throw 'Duplicate archive changed.' }
                # Refresh the surviving copy's recency so a later identical recreation
                # is considered newer than older, byte-distinct versions on recovery.
                $priorMetadata = Join-Path (Split-Path -Parent $priorFile) 'metadata.json'
                $meta = Get-Item -LiteralPath $priorMetadata -Force
                if ($meta.PSIsContainer -or ($meta.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unsafe surviving metadata.' }
                $record = Get-Content -LiteralPath $priorMetadata -Raw | ConvertFrom-Json
                if ($record.scope -ne $Paths.Scope -or $record.name -ine $Entry.Name -or $record.target -ine $Entry.Target) { throw 'Surviving metadata changed.' }
                $record | Add-Member -NotePropertyName lastSeenUtc -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force
                $tmp = Join-Path (Split-Path -Parent $priorFile) ([guid]::NewGuid().ToString()+'.tmp')
                [IO.File]::WriteAllText($tmp,($record|ConvertTo-Json -Depth 4),[Text.UTF8Encoding]::new($false))
                $backup = Join-Path (Split-Path -Parent $priorFile) ([guid]::NewGuid().ToString()+'.bak')
                [IO.File]::Replace($tmp,$priorMetadata,$backup)
                Remove-Item -LiteralPath $backup -Force

                Remove-Item -LiteralPath $source -Force
                Remove-Item -LiteralPath (Join-Path $new 'metadata.json') -Force
                Remove-Item -LiteralPath $new -Force
                return $prior.ArchiveId
            } finally { if ($null -ne $stream) { $stream.Dispose() } }
        }
    } catch { Write-Warning "Could not merge duplicate archive $Id; retaining recovery data: $($_.Exception.Message)" }
    return $null
}
function Invoke-Scan($Paths, [bool]$Move, [object[]]$ApprovedEntries) {
    Assert-SafeFolder $Paths.Home
    $policy = Get-Policy $Paths
    $candidates = @(Get-Candidates $Paths $policy)
    if ($PSBoundParameters.ContainsKey('ApprovedEntries')) {
        $candidates = @($candidates | Where-Object {
            $entry = $_
            @($ApprovedEntries | Where-Object {
                $_.Name -ieq $entry.Name -and $_.Source -ieq $entry.Source -and $_.Target -ieq $entry.Target
            }).Count -gt 0
        })
    }
    if (-not $Move) { return $candidates }
    $q = Join-Path $Paths.Home 'Quarantine'
    New-SafeFolder $q
    $moved = 0
    foreach ($entry in $candidates) {
        try {
            Assert-Leaf $entry.Name
            $src = Join-Path $Paths.Desktop $entry.Name
            if ($src -ine $entry.Source) { throw 'Source location changed.' }
            $f = Get-Item -LiteralPath $src -Force
            $shell = New-Object -ComObject WScript.Shell
            try { $target = Get-EligibleShortcut $f $Paths.Scope $shell } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell) }
            if (-not $target -or $target -ine $entry.Target) { continue }
            $id = [guid]::NewGuid().ToString()
            $dest = Join-Path $q $id
            New-SafeFolder $dest
            $record = [ordered]@{schema=1; scope=$Paths.Scope; name=$entry.Name; target=$entry.Target; origin=$Paths.Desktop; utc=[DateTime]::UtcNow.ToString('o')}
            [IO.File]::WriteAllText((Join-Path $dest 'metadata.json'), ($record | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
            Move-Item -LiteralPath $src -Destination (Join-Path $dest 'shortcut.lnk')
            $moved++
            $survivor = Merge-IdenticalArchive $Paths $id $entry
            if ($survivor) { Write-Log $Paths @{event='duplicate-quarantined';name=$entry.Name;id=$survivor} }
            else { Write-Log $Paths @{event='quarantined';name=$entry.Name;id=$id} }
        } catch { Write-Warning "Skipped shortcut $($entry.Name): $($_.Exception.Message)" }
    }
    Write-Log $Paths @{event='scan';name=$null;id=$null}
    [pscustomobject]@{Scope=$Paths.Scope; Candidates=$candidates.Count; Quarantined=$moved}
}
function Add-Allow($Paths, [string]$Filename) {
    Assert-Leaf $Filename
    if ([IO.Path]::GetExtension($Filename) -ine '.lnk') { throw 'Only .lnk filenames belong in the allowlist.' }
    $p = Get-Policy $Paths
    $p.names = @(@($p.names) + $Filename | Sort-Object -Unique)
    Write-Policy $Paths $p
}
function Get-RestoreCandidate($Paths, [string]$Id) {
    if ($Id -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') { throw 'Specify the quarantine directory GUID.' }
    Assert-SafeFolder $Paths.Home
    $q = Join-Path $Paths.Home 'Quarantine'
    Assert-SafeFolder $q
    $folder = Join-Path $q $Id
    Assert-SafeFolder $folder
    $metaFile = Get-Item -LiteralPath (Join-Path $folder 'metadata.json') -Force
    if ($metaFile.PSIsContainer -or ($metaFile.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unsafe metadata file.' }
    $m = Get-Content -LiteralPath $metaFile.FullName -Raw | ConvertFrom-Json
    if ($m.schema -ne 1 -or $m.scope -ne $Paths.Scope) { throw 'Invalid quarantine metadata.' }
    Assert-Leaf $m.name
    if ([IO.Path]::GetExtension($m.name) -ine '.lnk') { throw 'Not a shortcut.' }
    $src = Join-Path $folder 'shortcut.lnk'
    $dest = Join-Path $Paths.Desktop $m.name
    $source = Get-Item -LiteralPath $src -Force
    if ($source.PSIsContainer -or ($source.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unsafe archived shortcut.' }
    if ($Paths.Scope -eq 'Public') { Assert-SafeFolder $Paths.Desktop }
    $shell = New-Object -ComObject WScript.Shell
    try { $target = Get-EligibleShortcut $source $Paths.Scope $shell }
    finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell) }
    $status = 'Ready'
    if (-not $target -or $target -ine $m.target) { $status = 'InvalidTarget' }
    elseif (Test-Path -LiteralPath $dest) { $status = 'AlreadyExists' }
    elseif (-not [IO.File]::Exists($target)) { $status = 'MissingTarget' }
    else {
        $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($target))
        if ($drive.DriveType -notin @([IO.DriveType]::Fixed,[IO.DriveType]::Removable,[IO.DriveType]::Ram)) { $status = 'InvalidTarget' }
    }
    [pscustomobject]@{Name=$m.name;Source=$src;Destination=$dest;Target=$target;Status=$status;ArchiveId=$Id}
}
function Restore-Shortcut($Paths, [string]$Id, [bool]$Protect = $true) {
    $item = Get-RestoreCandidate $Paths $Id
    if ($item.Status -eq 'AlreadyExists') { throw 'A file with that name already exists; nothing overwritten.' }
    if ($item.Status -ne 'Ready') { throw "The archived shortcut no longer points to an existing eligible local application: $($item.Name). Nothing restored." }
    # A non-overwriting move. Do not change the policy until the target is validated.
    if ($Protect) { Add-Allow $Paths $item.Name }
    [IO.File]::Move($item.Source,$item.Destination)
    Write-Log $Paths @{event='restored';name=$item.Name;id=$Id}
}
function Restore-ForUninstall($Paths) {
    if (-not (Test-Path -LiteralPath $Paths.Home)) { return }
    $restoredNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $restoredCount = 0
    $archives = @(Get-ArchiveInventory $Paths | Sort-Object @{Expression={[DateTimeOffset]::Parse($_.QuarantinedAtUtc,[Globalization.CultureInfo]::InvariantCulture)};Descending=$true})
    foreach ($archive in $archives) {
        if ($restoredNames.Contains($archive.Name)) { continue }
        $item = Get-RestoreCandidate $Paths $archive.ArchiveId
        if ($item.Status -eq 'AlreadyExists') { [void]$restoredNames.Add($archive.Name); continue }
        if ($item.Status -ne 'Ready') { continue }
        # Task has been removed, so no policy change is needed. A failure aborts before purge.
        Restore-Shortcut $Paths $archive.ArchiveId $false
        $restoredCount++
        [void]$restoredNames.Add($archive.Name)
    }
    "Restored $restoredCount shortcut(s); obsolete or conflicting copies skipped."
}
function Get-TaskName([string]$Which) {
    if ($Which -eq 'Public') { return 'Desktop Shortcut Cleaner (Public)' }
    return "Desktop Shortcut Cleaner (Personal $($identity.User.Value))"
}
function Register-CleanerTask($Paths) {
    $service = New-Object -ComObject 'Schedule.Service'
    $service.Connect()
    $folder = $service.GetFolder('\')
    $task = $service.NewTask(0)
    $task.RegistrationInfo.Description = 'Quarantine new application shortcuts on sign-in and workstation unlock; no polling.'
    $task.Principal.UserId = $identity.Name
    $task.Principal.LogonType = 2 # TASK_LOGON_S4U (non-interactive, no stored password)
    $task.Principal.RunLevel = $(if ($Paths.Scope -eq 'Public') {1} else {0})
    $task.Settings.Enabled = $true
    $task.Settings.DisallowStartIfOnBatteries = $false
    $task.Settings.StopIfGoingOnBatteries = $false
    $task.Settings.WakeToRun = $false
    $task.Settings.ExecutionTimeLimit = 'PT2M'
    $task.Settings.MultipleInstances = 2 # TASK_INSTANCES_IGNORE_NEW
    $task.Settings.StartWhenAvailable = $false
    $logon = $task.Triggers.Create(9) # TASK_TRIGGER_LOGON
    $logon.UserId = $identity.Name
    $unlock = $task.Triggers.Create(11) # TASK_TRIGGER_SESSION_STATE_CHANGE
    $unlock.UserId = $identity.Name
    $unlock.StateChange = 8 # TASK_SESSION_UNLOCK
    $exec = $task.Actions.Create(0)
    $exec.Path = $winPS
    $installed = Join-Path $Paths.Home 'DesktopShortcutCleaner.ps1'
    $exec.Arguments = ('-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "{0}" -Action Clean -Scope {1}' -f $installed,$Paths.Scope)
    $exec.WorkingDirectory = $Paths.Home
    [void]$folder.RegisterTaskDefinition((Get-TaskName $Paths.Scope),$task,6,$identity.Name,$null,2,$null)
}
function Get-UninstallKey([string]$Which) {
    $hive = if ($Which -eq 'Public') { 'HKLM:' } else { 'HKCU:' }
    Join-Path $hive "Software\Microsoft\Windows\CurrentVersion\Uninstall\DesktopShortcutCleaner-$Which"
}
function Register-UninstallEntry($Paths) {
    $key = Get-UninstallKey $Paths.Scope
    $installed = Join-Path $Paths.Home 'DesktopShortcutCleaner.ps1'
    $command = ('"{0}" -NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "{1}" -Action Uninstall -Scope {2} -UninstallDialog' -f $winPS,$installed,$Paths.Scope)
    New-Item -Path $key -Force | Out-Null
    $values = [ordered]@{
        DisplayName = "Desktop Shortcut Cleaner ($($Paths.Scope))"
        DisplayVersion = $version
        Publisher = 'Ember Ash, an OpenAI Dot Assistant'
        InstallLocation = $Paths.Home
        UninstallString = $command
        URLInfoAbout = 'https://github.com/carstenknoch/desktop-shortcut-cleaner'
        DisplayIcon = "$winPS,0"
    }
    foreach ($entry in $values.GetEnumerator()) {
        New-ItemProperty -LiteralPath $key -Name $entry.Key -Value $entry.Value -PropertyType String -Force | Out-Null
    }
    foreach ($name in @('NoModify','NoRepair')) {
        New-ItemProperty -LiteralPath $key -Name $name -Value 1 -PropertyType DWord -Force | Out-Null
    }
}
function Assert-SafeTree([string]$Path) {
    Assert-SafeFolder $Path
    foreach ($item in @(Get-ChildItem -LiteralPath $Path -Force)) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse point found; keeping storage: $($item.FullName)" }
        if ($item.PSIsContainer) { Assert-SafeTree $item.FullName }
    }
}
function Remove-SafeTree([string]$Path) {
    # Do not follow reparse points. Avoid recursive deletion commands.
    Assert-SafeFolder $Path
    foreach ($item in @(Get-ChildItem -LiteralPath $Path -Force)) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse point found; keeping remaining storage: $($item.FullName)" }
        if ($item.PSIsContainer) { Remove-SafeTree $item.FullName }
        else { Remove-Item -LiteralPath $item.FullName -Force }
    }
    Remove-Item -LiteralPath $Path -Force
}
function Remove-CleanerTask([string]$Which) {
    $service = New-Object -ComObject 'Schedule.Service'
    $service.Connect()
    $folder = $service.GetFolder('\')
    $name = Get-TaskName $Which
    try { $task = $folder.GetTask($name) }
    catch {
        if ($_.Exception.HResult -eq -2147024894 -or ($null -ne $_.Exception.InnerException -and $_.Exception.InnerException.HResult -eq -2147024894)) { return }
        throw
    }
    $task.Enabled = $false
    $deadline = [DateTime]::UtcNow.AddSeconds(130)
    while ($task.GetInstances(0).Count -gt 0) {
        if ([DateTime]::UtcNow -gt $deadline) { throw 'A scan is still running. Retry uninstall; the task is disabled.' }
        Start-Sleep -Milliseconds 250
    }
    $folder.DeleteTask($name,0)
}
function Remove-CleanerStorage($Paths) {
    if (-not (Test-Path -LiteralPath $Paths.Home)) { return }
    Assert-SafeTree $Paths.Home
    Remove-SafeTree $Paths.Home
}
function New-UninstallForm {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $form = New-Object Windows.Forms.Form
    $form.Text = 'Desktop Shortcut Cleaner'
    $form.StartPosition = 'CenterScreen'
    $form.ClientSize = [Drawing.Size]::new(560,200)
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $label = New-Object Windows.Forms.Label
    $label.Text = 'Uninstall removes the cleaner, its configuration and quarantine permanently. You may first restore shortcuts to applications that still exist. Obsolete shortcuts and names already on the desktop are skipped.'
    $label.SetBounds(18,15,524,85)
    $label.AutoSize = $false
    $form.Controls.Add($label)
    $plain = New-Object Windows.Forms.Button
    $plain.Text = 'Uninstall'
    $plain.SetBounds(195,120,145,35)
    $plain.DialogResult = [Windows.Forms.DialogResult]::OK
    $form.Controls.Add($plain)
    $restore = New-Object Windows.Forms.Button
    $restore.Text = 'Restore shortcuts and uninstall'
    $restore.SetBounds(18,120,170,55)
    $restore.DialogResult = [Windows.Forms.DialogResult]::Yes
    $form.Controls.Add($restore)
    $cancel = New-Object Windows.Forms.Button
    $cancel.Text = 'Cancel'
    $cancel.SetBounds(350,120,125,35)
    $cancel.DialogResult = [Windows.Forms.DialogResult]::Cancel
    $form.Controls.Add($cancel)
    $form.AcceptButton = $plain
    $form.CancelButton = $cancel
    [pscustomobject]@{Form=$form;Plain=$plain;Restore=$restore;Cancel=$cancel;Intro=$label}
}
function Show-UninstallChoice {
    $ui = New-UninstallForm
    try { return $ui.Form.ShowDialog() }
    finally { $ui.Form.Dispose() }
}
function Complete-Uninstall($Paths) {
    Remove-CleanerStorage $Paths
    $key = Get-UninstallKey $Paths.Scope
    if (Test-Path -LiteralPath $key) { Remove-Item -LiteralPath $key -Force }
    "Uninstalled $($Paths.Scope), including its configuration, logs and quarantine."
}
function Uninstall-Cleaner($Paths, [bool]$Restore = $false) {
    if (Test-Path -LiteralPath $Paths.Home) { Assert-SafeTree $Paths.Home }
    Remove-CleanerTask $Paths.Scope
    if ($Restore) { Restore-ForUninstall $Paths }
    Complete-Uninstall $Paths
}
function Assert-InstallIdentity([string]$ExpectedSid) {
    $sid = $identity.User.Value
    if ($ExpectedSid -and $ExpectedSid -ne $sid) {
        throw "This process belongs to $($identity.Name), not the expected user SID. No installation was performed."
    }
    # An over-the-shoulder UAC credential prompt can switch the profile.
    # Verify the Explorer shell owner in this session before touching either scope.
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $owners = @(
        Get-CimInstance Win32_Process -Filter "Name='explorer.exe' AND SessionId=$session" |
            ForEach-Object {
                $owner = Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid
                if ($owner.ReturnValue -eq 0 -and $owner.Sid) { $owner.Sid }
            } | Sort-Object -Unique
    )
    if ($owners.Count -gt 0 -and ($owners.Count -ne 1 -or $owners[0] -ne $sid)) {
        throw 'The signed-in desktop user differs from the elevated process. Sign in as the intended administrator; do not enter another account''s credentials.'
    }
    if ($owners.Count -eq 0 -and -not $ExpectedSid) {
        throw 'Cannot identify the desktop user. For a headless install, specify -ExpectedUserSid from the intended user''s whoami /user output.'
    }
}
function Get-InstallInventory($Paths) {
    # A missing or inaccessible Desktop is not an empty Desktop.
    $folder = Get-Item -LiteralPath $Paths.Desktop -Force -ErrorAction Stop
    if (-not $folder.PSIsContainer) { throw "Not a Desktop directory: $($Paths.Desktop)" }
    if ($Paths.Scope -eq 'Public') { Assert-SafeFolder $Paths.Desktop }
    $all = @(Get-ChildItem -LiteralPath $Paths.Desktop -Force -File -Filter '*.lnk' -ErrorAction Stop)
    $eligible = @(Get-Candidates $Paths ([pscustomobject]@{schema=1;names=@()}))
    [pscustomobject]@{ All=$all; Eligible=$eligible; Excluded=$all.Count-$eligible.Count }
}
function Get-InstallPlan($Paths, [bool]$Headless) {
    if (Test-Path -LiteralPath $Paths.Home) { Assert-SafeFolder $Paths.Home }
    $policyPath = Join-Path $Paths.Home 'allowlist.json'
    $existing = Test-Path -LiteralPath $policyPath
    if ($existing) {
        $item = Get-Item -LiteralPath $policyPath -Force
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unsafe allowlist: $policyPath" }
    }
    $previous = if ($existing) { Get-Policy $Paths } else { [pscustomobject]@{schema=1;names=@()} }
    $inventory = Get-InstallInventory $Paths
    # Standard upgrades never rewrite the allowlist, never perform a first scan,
    # and never automatically protect previously unprotected names.
    $selection = -not $Headless -and -not $existing
    $desired = if ($Headless -and -not $existing) {
        # Explicit unattended fresh-install mode retains the historic safe baseline.
        [pscustomobject]@{schema=1;names=@($inventory.All | ForEach-Object Name)}
    } else { $previous }
    $policyHash = if ($existing) { (Get-FileHash -LiteralPath $policyPath).Hash } else { '' }
    [pscustomobject]@{
        Paths=$Paths; Existing=$existing; Previous=$previous; Inventory=$inventory
        Selection=$selection; Desired=$desired; ToQuarantine=@(); PolicyHash=$policyHash
    }
}
function Get-InstallRows($Plans) {
    foreach ($plan in @($Plans | Where-Object Selection)) {
        foreach ($candidate in @($plan.Inventory.Eligible | Sort-Object Name)) {
            [pscustomobject]@{
                Scope=$plan.Paths.Scope; Name=$candidate.Name; Target=$candidate.Target
                Keep=$true; Eligible=$true; Candidate=$candidate
            }
        }
    }
}
function Set-InstallSelections($Plans, $Rows) {
    foreach ($plan in @($Plans | Where-Object Selection)) {
        $mine = @($Rows | Where-Object Scope -eq $plan.Paths.Scope)
        $names = @($mine | Where-Object Keep | ForEach-Object { Assert-Leaf $_.Name; $_.Name })
        $plan.Desired = [pscustomobject]@{schema=1;names=@($names | Sort-Object -Unique)}
        $plan.ToQuarantine = @($mine | Where-Object { $_.Eligible -and -not $_.Keep } | ForEach-Object Candidate)
    }
}
function Assert-InstallPlanCurrent($Plan) {
    $policyPath = Join-Path $Plan.Paths.Home 'allowlist.json'
    $hasPolicy = Test-Path -LiteralPath $policyPath -PathType Leaf
    if ($hasPolicy -ne $Plan.Existing) { throw "The $($Plan.Paths.Scope) protected-shortcuts list changed during setup. Start again." }
    if ($hasPolicy -and (Get-FileHash -LiteralPath $policyPath).Hash -ne $Plan.PolicyHash) {
        throw "The $($Plan.Paths.Scope) protected-shortcuts list changed during setup. Start again."
    }
    # Verify the complete reviewed set of eligible filenames and targets again
    # before creating folders, saving preferences or moving anything.
    if ($Plan.Selection) {
        $fresh = Get-InstallInventory $Plan.Paths
        $before = @($Plan.Inventory.Eligible | Sort-Object Name | ForEach-Object { $_.Name + '|' + $_.Target })
        $after = @($fresh.Eligible | Sort-Object Name | ForEach-Object { $_.Name + '|' + $_.Target })
        if ($before.Count -ne $after.Count -or ($before -join "|") -cne ($after -join "|")) {
            throw "Eligible $($Plan.Paths.Scope) shortcuts changed during setup. Start again."
        }
    }
}
function New-InstallForm($Plans, $Rows) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $form = New-Object Windows.Forms.Form
    $form.Text = "Install Desktop Shortcut Cleaner"
    $form.StartPosition = 'CenterScreen'
    $form.Size = New-Object Drawing.Size(1000,650)
    $form.MinimumSize = New-Object Drawing.Size(800,500)
    $form.AutoScaleMode = 'Font'
    $form.Font = New-Object Drawing.Font('Segoe UI',10)
    $layout = New-Object Windows.Forms.TableLayoutPanel
    $layout.Dock = 'Fill'
    $layout.Padding = New-Object Windows.Forms.Padding(12)
    $layout.ColumnCount = 1
    $layout.RowCount = 4
    [void]$layout.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize')))
    [void]$layout.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize')))
    [void]$layout.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent',100)))
    [void]$layout.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize')))
    $form.Controls.Add($layout)
    $intro = New-Object Windows.Forms.Label
    $intro.AutoSize = $true
    $intro.Text = 'Select the application shortcuts you want to keep on your desktop. All other application shortcuts will be removed, including new ones created by applications in the future. Removed shortcuts are held in a local quarantine. On uninstall you can discard them permanently or restore shortcuts to applications that are still installed.' + [Environment]::NewLine + [Environment]::NewLine + 'Existing application shortcuts start selected; uncheck those you want removed now. The cleaner runs at sign-in and unlock. Documents, folder shortcuts, website links and unsupported shortcuts remain untouched.'
    if (@($Plans.Paths.Scope) -contains 'Public') { $intro.Text += ' The Public Desktop is shared by all interactive users.' }
    $intro.MaximumSize = New-Object Drawing.Size(900,0)
    $layout.Controls.Add($intro,0,0)
    $summary = New-Object Windows.Forms.Label
    $summary.AutoSize = $true
    $summary.Text = (@($Plans | ForEach-Object {
        $prefix = "$($_.Paths.Scope): $($_.Paths.Desktop)"
        if ($_.Selection) { "$prefix ($($_.Inventory.Eligible.Count) eligible, $($_.Inventory.Excluded) unsupported .lnk files left alone)" }
        else { "$prefix (upgrade only; existing Keep list unchanged)" }
    }) -join [Environment]::NewLine)
    $summary.MaximumSize = New-Object Drawing.Size(900,0)
    $layout.Controls.Add($summary,0,1)
    $grid = New-Object Windows.Forms.DataGridView
    $grid.Dock = 'Fill'
    $grid.AllowUserToAddRows = $false
    $grid.AllowUserToDeleteRows = $false
    $grid.AllowUserToResizeRows = $false
    $grid.RowHeadersVisible = $false
    $grid.MultiSelect = $false
    $grid.SelectionMode = 'FullRowSelect'
    $grid.AutoSizeRowsMode = 'None'
    $grid.RowTemplate.Height = 25
    $keepCol = New-Object Windows.Forms.DataGridViewCheckBoxColumn
    $keepCol.HeaderText = 'Keep'
    $keepCol.Width = 60
    $keepCol.SortMode = 'NotSortable'
    [void]$grid.Columns.Add($keepCol)
    foreach ($definition in @(@('Desktop',85),@('Shortcut',240),@('Application target',350))) {
        $column = New-Object Windows.Forms.DataGridViewTextBoxColumn
        $column.HeaderText = $definition[0]
        $column.Width = $definition[1]
        $column.ReadOnly = $true
        $column.SortMode = 'NotSortable'
        if ($definition[0] -eq 'Application target') { $column.AutoSizeMode = 'Fill' }
        [void]$grid.Columns.Add($column)
    }
    foreach ($row in @($Rows)) {
        $idx = $grid.Rows.Add([bool]$row.Keep, $row.Scope, $row.Name, $row.Target)
        $grid.Rows[$idx].Tag = $row
    }
    $grid.Add_CurrentCellDirtyStateChanged({
        param($sender,$eventArgs)
        if ($sender.IsCurrentCellDirty) { [void]$sender.CommitEdit([Windows.Forms.DataGridViewDataErrorContexts]::Commit) }
    })
    $layout.Controls.Add($grid,0,2)
    $buttons = New-Object Windows.Forms.FlowLayoutPanel
    $buttons.AutoSize = $true
    $buttons.Dock = 'Fill'
    $buttons.FlowDirection = 'RightToLeft'
    $cancel = New-Object Windows.Forms.Button
    $cancel.Text = 'Cancel'
    $cancel.AutoSize = $true
    $cancel.DialogResult = [Windows.Forms.DialogResult]::Cancel
    $next = New-Object Windows.Forms.Button
    $next.Text = 'Install'
    $next.AutoSize = $true
    $next.DialogResult = [Windows.Forms.DialogResult]::OK
    $buttons.Controls.Add($cancel)
    $buttons.Controls.Add($next)
    $layout.Controls.Add($buttons,0,3)
    $form.CancelButton = $cancel
    # Enter is deliberately not assigned an AcceptButton: user must select Install.
    [pscustomobject]@{Form=$form;Grid=$grid;Next=$next;Cancel=$cancel;Intro=$intro}
}
function Read-InstallSelections($ReviewUi) {
    [void]$ReviewUi.Grid.EndEdit()
    foreach ($gridRow in $ReviewUi.Grid.Rows) {
        $gridRow.Tag.Keep = [bool]$gridRow.Cells[0].Value
    }
}
function Show-InstallSelection($Plans) {
    $rows = @(Get-InstallRows $Plans)
    $ui = New-InstallForm $Plans $rows
    try {
        if ($ui.Form.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return $false }
        Read-InstallSelections $ui
        Set-InstallSelections $Plans $rows
        return $true
    } finally { $ui.Form.Dispose() }
}

function Assert-PublicTaskOwner {
    $task = Get-ScheduledTask -TaskName 'Desktop Shortcut Cleaner (Public)' -TaskPath '\' -ErrorAction SilentlyContinue
    if ($null -eq $task) { return }
    $user = $task.Principal.UserId
    $ownerSid = if ($user -match '^S-1-') { $user } else {
        ([Security.Principal.NTAccount]::new($user)).Translate([Security.Principal.SecurityIdentifier]).Value
    }
    if ($ownerSid -ne $identity.User.Value) {
        throw 'The Public Desktop task belongs to a different user. Sign in as its owner to upgrade it.'
    }
}
function Apply-InstallSelection($Plan) {
    if (-not $Plan.Selection) { throw 'A first-install selection is required.' }
    $Paths = $Plan.Paths
    Write-Policy $Paths $Plan.Desired
    New-SafeFolder (Join-Path $Paths.Home 'Quarantine')
    $moved = 0
    if ($Plan.ToQuarantine.Count -gt 0) {
        $scan = Invoke-Scan $Paths $true -ApprovedEntries $Plan.ToQuarantine
        $moved = $scan.Quarantined
        if ($moved -ne $Plan.ToQuarantine.Count) { Write-Warning "Only $moved of $($Plan.ToQuarantine.Count) approved shortcuts could be quarantined. See the logs/report." }
    }
    return $moved
}
function Get-ArchiveInventory($Paths) {
    if (-not (Test-Path -LiteralPath $Paths.Home)) { return }
    Assert-SafeFolder $Paths.Home
    $q = Join-Path $Paths.Home 'Quarantine'
    if (-not (Test-Path -LiteralPath $q)) { return }
    Assert-SafeFolder $q
    foreach ($folder in @(Get-ChildItem -LiteralPath $q -Directory -Force)) {
        try {
            if ($folder.Name -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') { throw 'Unrecognized archive name.' }
            Assert-SafeFolder $folder.FullName
            $shortcutPath = Join-Path $folder.FullName 'shortcut.lnk'
            if (-not (Test-Path -LiteralPath $shortcutPath -PathType Leaf)) { continue } # Already restored or incomplete.
            $shortcut = Get-Item -LiteralPath $shortcutPath -Force
            $metaFile = Get-Item -LiteralPath (Join-Path $folder.FullName 'metadata.json') -Force
            if ($metaFile.PSIsContainer -or ($metaFile.Attributes -band [IO.FileAttributes]::ReparsePoint) -or ($shortcut.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unsafe archive file.' }
            $m = Get-Content -LiteralPath $metaFile.FullName -Raw | ConvertFrom-Json
            if ($m.schema -ne 1 -or $m.scope -ne $Paths.Scope) { throw 'Unexpected archive metadata.' }
            Assert-Leaf $m.name
            if ([IO.Path]::GetExtension($m.name) -ine '.lnk') { throw 'Not a shortcut.' }
            $recency = if ($m.PSObject.Properties['lastSeenUtc']) { $m.lastSeenUtc } else { $m.utc }
            $null = [DateTimeOffset]::Parse($recency,[Globalization.CultureInfo]::InvariantCulture)
            [pscustomobject]@{Scope=$Paths.Scope;Name=$m.name;QuarantinedAtUtc=$recency;ArchiveId=$folder.Name;Target=$m.target}
        } catch { Write-Warning "Skipped archive $($folder.Name): $($_.Exception.Message)" }
    }
}
function Install-Cleaner($Plan, [string]$SourcePath = $PSCommandPath) {
    $Paths = $Plan.Paths
    if (-not $isAdmin) { throw 'Installation requires Administrator PowerShell for the native non-interactive task. Sign in as the intended account.' }
    New-SafeFolder $Paths.Home
    $installed = Join-Path $Paths.Home 'DesktopShortcutCleaner.ps1'
    if (Test-Path -LiteralPath $installed) {
        $item = Get-Item -LiteralPath $installed -Force
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unsafe installed script: $installed" }
    }
    if ($SourcePath -ine $installed) { Copy-Item -LiteralPath $SourcePath -Destination $installed -Force }
    $moved = 0
    if ($Plan.Selection) { $moved = Apply-InstallSelection $Plan }
    elseif (-not $Plan.Existing) { Write-Policy $Paths $Plan.Desired }
    New-SafeFolder (Join-Path $Paths.Home 'Quarantine')
    Register-CleanerTask $Paths
    Register-UninstallEntry $Paths
    [pscustomobject]@{Scope=$Paths.Scope;Version=$version;Task=(Get-TaskName $Paths.Scope);Preserved=@((Get-Policy $Paths).names).Count;Quarantined=$moved;Storage=$Paths.Home}
}
function New-TestLink($Shell, [string]$File, [string]$Target) {
    $lnk = $Shell.CreateShortcut($File)
    $lnk.TargetPath = $Target
    $lnk.Save()
}
function Invoke-SelfTest {
    $root = Join-Path ([IO.Path]::GetTempPath()) ('DesktopShortcutCleaner-test-' + [guid]::NewGuid().ToString())
    New-SafeFolder $root
    $desktop = Join-Path $root 'Desktop'
    $dataHome = Join-Path $root 'Data'
    New-SafeFolder $desktop
    New-SafeFolder $dataHome
    $paths = [pscustomobject]@{Desktop=$desktop;Home=$dataHome;Scope='Personal'}
    $shell = New-Object -ComObject WScript.Shell
    try {
        $target = Join-Path $root 'SyntheticApp.exe'
        [IO.File]::WriteAllText($target,'not an executable; test only')
        New-TestLink $shell (Join-Path $desktop 'Existing.lnk') $target
        Write-Policy $paths ([pscustomobject]@{schema=1;names=@('Existing.lnk')})
        New-TestLink $shell (Join-Path $desktop 'NewApp.lnk') $target
        [IO.File]::WriteAllText((Join-Path $desktop 'document.txt'),'keep')
        New-TestLink $shell (Join-Path $desktop 'document.lnk') (Join-Path $desktop 'document.txt')
        New-TestLink $shell (Join-Path $desktop 'folder.lnk') $root
        New-TestLink $shell (Join-Path $desktop 'system.lnk') (Join-Path $env:SystemRoot 'explorer.exe')
        [IO.File]::WriteAllText((Join-Path $desktop 'website.url'),'[InternetShortcut]')
        [IO.File]::WriteAllText((Join-Path $desktop 'invalid.lnk'),'invalid')
        $report = @(Invoke-Scan $paths $false)
        if ($report.Count -ne 1 -or $report[0].Name -ne 'NewApp.lnk' -or -not (Test-Path -LiteralPath (Join-Path $desktop 'NewApp.lnk'))) { throw 'Report-only test failed.' }
        $result = Invoke-Scan $paths $true
        if ($result.Quarantined -ne 1 -or (Test-Path -LiteralPath (Join-Path $desktop 'NewApp.lnk'))) { throw 'Quarantine test failed.' }
        foreach ($keep in @('Existing.lnk','document.txt','document.lnk','folder.lnk','system.lnk','website.url','invalid.lnk')) {
            if (-not (Test-Path -LiteralPath (Join-Path $desktop $keep))) { throw "Preservation test failed: $keep" }
        }
        $archives = @(Get-ChildItem -LiteralPath (Join-Path $dataHome 'Quarantine') -Directory)
        if ($archives.Count -ne 1) { throw 'Archive count test failed.' }
        Restore-Shortcut $paths $archives[0].Name
        if (-not (Test-Path -LiteralPath (Join-Path $desktop 'NewApp.lnk')) -or @(Invoke-Scan $paths $false).Count -ne 0) { throw 'Restore/allowlist test failed.' }
        Assert-Leaf 'test.lnk'
        try { Assert-Leaf '..\escape.lnk'; throw 'Unsafe leaf was accepted.' } catch { if ($_.Exception.Message -eq 'Unsafe leaf was accepted.') { throw } }
        [pscustomobject]@{Result='PASS';Checks='report-only, quarantine, 7 preserved items, restore, allowlist, path guard';TestFolder=$root}
    } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell) }
}
if (($RestoreOnUninstall -or $UninstallDialog) -and $Action -ne 'Uninstall') { throw 'Uninstall options require -Action Uninstall.' }
if ($RestoreOnUninstall -and $UninstallDialog) { throw 'Choose either interactive or explicit restore uninstall.' }
if ($Action -eq 'SelfTest') { Invoke-SelfTest; return }
$scopes = if ($Scope -eq 'Both') { @('Personal','Public') } else { @($Scope) }
if ($Scope -eq 'Both' -and $Action -eq 'Restore') { throw 'Choose Personal or Public for this action.' }
# For Installed Apps removal of Public scope, request normal UAC only from
# the protected installed copy; never elevate a user-writable script.
if ($Action -eq 'Uninstall' -and $Scope -eq 'Public' -and -not $isAdmin) {
    $expected = Join-Path (Get-Paths 'Public').Home 'DesktopShortcutCleaner.ps1'
    if ($PSCommandPath -ine $expected) { throw 'Use Installed Apps or Administrator PowerShell for Public uninstall.' }
    Assert-SafeFolder (Split-Path -Parent $expected)
    $item = Get-Item -LiteralPath $expected -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unsafe uninstaller location.' }
    $extra = if ($UninstallDialog) { ' -UninstallDialog' } elseif ($RestoreOnUninstall) { ' -RestoreOnUninstall' } else { '' }
    $elevated = Start-Process -FilePath $winPS -Verb RunAs -ArgumentList ('-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "{0}" -Action Uninstall -Scope Public{1}' -f $expected,$extra) -Wait -PassThru -WindowStyle Hidden
    if ($elevated.ExitCode -ne 0) { throw "Public uninstall failed (exit code $($elevated.ExitCode))." }
    return
}
if ($scopes -contains 'Public' -and $Action -notin @('Report','ListArchive') -and -not $isAdmin) { throw 'Public operations require Administrator PowerShell. Personal operations must run as the intended user.' }
if ($Action -eq 'Install') {
    if (-not $isAdmin) { throw 'Installation requires Administrator PowerShell. Sign in as the intended user; do not use a different administrator account.' }
    Assert-InstallIdentity $ExpectedUserSid
    if ($scopes -contains 'Public') { Assert-PublicTaskOwner }
    # Only new scopes show the one selection dialog; upgrade preserves policy.
    $plans = @($scopes | ForEach-Object { Get-InstallPlan (Get-Paths $_) $Unattended.IsPresent })
    if (@($plans | Where-Object Selection).Count -gt 0) {
        if (-not (Show-InstallSelection $plans)) { 'Installation cancelled. Nothing changed.'; return }
    }
    foreach ($plan in $plans) { Assert-InstallPlanCurrent $plan }
    foreach ($plan in $plans) { Install-Cleaner $plan }
    return
}
if ($Action -eq 'Uninstall') {
    if ($Unattended) { throw '-Unattended applies only to Install.' }
    Assert-InstallIdentity $ExpectedUserSid
    if ($scopes -contains 'Public') {
        if ($PSCommandPath -ieq (Join-Path (Get-Paths 'Personal').Home 'DesktopShortcutCleaner.ps1')) { throw 'Use the protected installed Public copy in Administrator PowerShell for Public uninstall.' }
        Assert-PublicTaskOwner
    }
    $pathsToRemove = @($scopes | ForEach-Object { Get-Paths $_ })
    # Refuse unsafe storage before removing either scope.
    foreach ($paths in $pathsToRemove) {
        if (Test-Path -LiteralPath $paths.Home) { Assert-SafeTree $paths.Home }
    }
    $restore = $RestoreOnUninstall.IsPresent
    if ($UninstallDialog) {
        $choice = Show-UninstallChoice
        if ($choice -notin @([Windows.Forms.DialogResult]::OK,[Windows.Forms.DialogResult]::Yes)) { 'Uninstall cancelled. Nothing changed.'; return }
        $restore = $choice -eq [Windows.Forms.DialogResult]::Yes
    }
    foreach ($paths in $pathsToRemove) { Remove-CleanerTask $paths.Scope }
    if ($restore) { foreach ($paths in $pathsToRemove) { Restore-ForUninstall $paths } }
    foreach ($paths in $pathsToRemove) { Complete-Uninstall $paths }
    return
}
if ($Unattended -or $ExpectedUserSid) { throw 'These options are valid only with -Action Install; ExpectedUserSid is also valid with Uninstall.' }
foreach ($which in $scopes) {
    $paths = Get-Paths $which
    switch ($Action) {
        'Report' { Invoke-Scan $paths $false }
        'ListArchive' { Get-ArchiveInventory $paths }
        'Clean' { Invoke-Scan $paths $true }
        'Restore' { Restore-Shortcut $paths $ArchiveId }
    }
}
