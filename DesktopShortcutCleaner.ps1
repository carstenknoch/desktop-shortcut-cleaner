# Desktop Shortcut Cleaner, v1.0.3
# SPDX-License-Identifier: MIT
# Author: Ember Ash
# Run in Windows PowerShell 5.1 or later. Only application .lnk files are eligible.
[CmdletBinding()]
param(
    [ValidateSet('Install','Report','Clean','Allow','Restore','Uninstall','UninstallDialog','SelfTest')]
    [string]$Action = 'Report',
    [ValidateSet('Personal','Public','Both')]
    [string]$Scope = 'Personal',
    [string]$Name,
    [string]$ArchiveId,
    [ValidateSet('Keep','Restore','Purge')]
    [string]$UninstallMode = 'Keep'
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
$isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$version = '1.0.3'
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
    $policy = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
    if ($policy.schema -ne 1) { throw 'Unsupported allowlist format.' }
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
function Invoke-Scan($Paths, [bool]$Move) {
    Assert-SafeFolder $Paths.Home
    $policy = Get-Policy $Paths
    $candidates = @(Get-Candidates $Paths $policy)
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
            Write-Log $Paths @{event='quarantined';name=$entry.Name;id=$id}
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
function Restore-Shortcut($Paths, [string]$Id) {
    if ($Id -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') { throw 'Specify the quarantine directory GUID.' }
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
    if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { throw 'No archived shortcut found.' }
    $source = Get-Item -LiteralPath $src -Force
    if ($source.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unsafe archived shortcut.' }
    if (Test-Path -LiteralPath $dest) { throw 'A file with that name already exists; nothing overwritten.' }
    if ($Paths.Scope -eq 'Public') { Assert-SafeFolder $Paths.Desktop }
    Add-Allow $Paths $m.name
    Move-Item -LiteralPath $src -Destination $dest
    Write-Log $Paths @{event='restored';name=$m.name;id=$Id}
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
    $command = ('"{0}" -NoLogo -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "{1}" -Action UninstallDialog -Scope {2}' -f $winPS,$installed,$Paths.Scope)
    New-Item -Path $key -Force | Out-Null
    $values = [ordered]@{
        DisplayName = "Desktop Shortcut Cleaner ($($Paths.Scope))"
        DisplayVersion = $version
        Publisher = 'Ember Ash'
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
function Restore-AllShortcuts($Paths) {
    $q = Join-Path $Paths.Home 'Quarantine'
    if (-not (Test-Path -LiteralPath $q)) { return }
    Assert-SafeTree $q
    $failed = @()
    foreach ($entry in @(Get-ChildItem -LiteralPath $q -Force)) {
        if (-not $entry.PSIsContainer -or $entry.Name -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
            $failed += "Unrecognized archive: $($entry.Name)"
            continue
        }
        $files = @(Get-ChildItem -LiteralPath $entry.FullName -Force)
        if (@($files | Where-Object { $_.PSIsContainer -or $_.Name -notin @('metadata.json','shortcut.lnk') }).Count -gt 0) {
            $failed += "Unexpected archive contents: $($entry.Name)"
            continue
        }
        if (-not (Test-Path -LiteralPath (Join-Path $entry.FullName 'shortcut.lnk') -PathType Leaf)) {
            # Prior restores leave metadata but no shortcut. Require a matching
            # restore event; uncertain/incomplete archives are retained.
            try {
                $log = Join-Path $Paths.Home 'events.jsonl'
                $restored = @(Get-Content -LiteralPath $log | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.event -eq 'restored' -and $_.id -eq $entry.Name })
                if (-not $restored.Count) { throw 'No restoration record.' }
            } catch { $failed += "Incomplete archive: $($entry.Name)" }
            continue
        }
        try { Restore-Shortcut $Paths $entry.Name }
        catch { $failed += "$($entry.Name): $($_.Exception.Message)" }
    }
    if ($failed.Count) { throw ("Some shortcuts could not be restored. Recovery data was retained:" + [Environment]::NewLine + ($failed -join [Environment]::NewLine)) }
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
function Remove-CleanerStorage($Paths, [string]$Mode) {
    if (-not (Test-Path -LiteralPath $Paths.Home)) { return }
    Assert-SafeFolder $Paths.Home
    if ($Mode -in @('Restore','Purge')) { Assert-SafeTree $Paths.Home }
    if ($Mode -eq 'Restore') {
        $allowed = @('DesktopShortcutCleaner.ps1','DesktopShortcutCleanerLauncher.exe','allowlist.json','events.jsonl','Quarantine')
        $unknown = @(Get-ChildItem -LiteralPath $Paths.Home -Force | Where-Object { $_.Name -notin $allowed })
        if ($unknown.Count) { throw 'Unrecognized files in the cleaner directory. Review them first; recovery data retained.' }
        Restore-AllShortcuts $Paths
    }
    if ($Mode -in @('Restore','Purge')) {
        Remove-SafeTree $Paths.Home
    } else {
        foreach ($name in @('DesktopShortcutCleaner.ps1','DesktopShortcutCleanerLauncher.exe')) {
            $file = Join-Path $Paths.Home $name
            if (Test-Path -LiteralPath $file) {
                $item = Get-Item -LiteralPath $file -Force
                if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unexpected program file; not removed: $file" }
                Remove-Item -LiteralPath $file -Force
            }
        }
    }
}
function Uninstall-Cleaner($Paths,[string]$Mode) {
    Remove-CleanerTask $Paths.Scope
    # On failed restoration keep the entry and program so the user can retry.
    Remove-CleanerStorage $Paths $Mode
    $key = Get-UninstallKey $Paths.Scope
    if (Test-Path -LiteralPath $key) { Remove-Item -LiteralPath $key -Force }
    "Uninstalled $($Paths.Scope). Recovery-data choice: $Mode."
}
function Show-UninstallDialog($Paths) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $form = New-Object Windows.Forms.Form
    $form.Text = "Uninstall Desktop Shortcut Cleaner ($($Paths.Scope))"
    $form.StartPosition = 'CenterScreen'
    $form.ClientSize = New-Object Drawing.Size(610,260)
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.AutoScaleMode = 'Font'
    $form.Font = New-Object Drawing.Font('Segoe UI',10)
    $title = New-Object Windows.Forms.Label
    $title.Text = 'What should happen to your quarantined shortcuts and recovery data?'
    $title.Location = New-Object Drawing.Point(18,18)
    $title.Size = New-Object Drawing.Size(575,45)
    $form.Controls.Add($title)
    $options = @(
        @('Keep','Remove the cleaner; keep quarantine, settings and logs.'),
        @('Restore','Restore quarantined shortcuts, then remove all cleaner data.'),
        @('Purge','Remove the cleaner and permanently discard all its data.')
    )
    $buttons = @()
    for ($i=0;$i -lt $options.Count;$i++) {
        $radio = New-Object Windows.Forms.RadioButton
        $radio.Text = $options[$i][1]
        $radio.Tag = $options[$i][0]
        $radio.Location = New-Object Drawing.Point(18,(70 + 39*$i))
        $radio.Size = New-Object Drawing.Size(570,34)
        $form.Controls.Add($radio)
        $buttons += $radio
    }
    $buttons[0].Checked = $true
    $ok = New-Object Windows.Forms.Button
    $ok.Text = 'Uninstall'
    $ok.Location = New-Object Drawing.Point(378,210)
    $ok.Size = New-Object Drawing.Size(100,34)
    $ok.DialogResult = [Windows.Forms.DialogResult]::OK
    $form.Controls.Add($ok)
    $cancel = New-Object Windows.Forms.Button
    $cancel.Text = 'Cancel'
    $cancel.Location = New-Object Drawing.Point(490,210)
    $cancel.Size = New-Object Drawing.Size(100,34)
    $cancel.DialogResult = [Windows.Forms.DialogResult]::Cancel
    $form.Controls.Add($cancel)
    $form.AcceptButton = $ok
    $form.CancelButton = $cancel
    try {
        if ($form.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return }
        $mode = ($buttons | Where-Object Checked).Tag
        if ($mode -eq 'Purge') {
            $confirm = [Windows.Forms.MessageBox]::Show('Permanently discard all quarantined shortcuts for this scope? This cannot be undone.','Confirm permanent deletion','YesNo','Warning','Button2')
            if ($confirm -ne [Windows.Forms.DialogResult]::Yes) { return }
        }
        try {
            Uninstall-Cleaner $Paths $mode | Out-Null
            $msg = if ($mode -eq 'Keep') { "Uninstalled. Recovery files remain at: $($Paths.Home)" } else { 'Uninstalled successfully.' }
            [void][Windows.Forms.MessageBox]::Show($msg,'Desktop Shortcut Cleaner','OK','Information')
        } catch {
            [void][Windows.Forms.MessageBox]::Show($_.Exception.Message,'Uninstall not completed','OK','Warning')
            throw
        }
    } finally { $form.Dispose() }
}

function Install-Cleaner($Paths) {
    if (-not $isAdmin) { throw 'Installation requires Administrator PowerShell for the native non-interactive task. Sign in as the intended account.' }
    New-SafeFolder $Paths.Home
    $installed = Join-Path $Paths.Home 'DesktopShortcutCleaner.ps1'
    if ($PSCommandPath -ine $installed) { Copy-Item -LiteralPath $PSCommandPath -Destination $installed -Force }
    if (-not (Test-Path -LiteralPath (Join-Path $Paths.Home 'allowlist.json'))) {
        # Preserve all existing .lnk filenames, including intentionally created ones.
        $existing = @(Get-ChildItem -LiteralPath $Paths.Desktop -File -Force -Filter '*.lnk' | ForEach-Object Name)
        Write-Policy $Paths ([pscustomobject]@{schema=1;names=$existing})
    }
    New-SafeFolder (Join-Path $Paths.Home 'Quarantine')
    Register-CleanerTask $Paths
    Register-UninstallEntry $Paths
    [pscustomobject]@{Scope=$Paths.Scope;Version=$version;Task=(Get-TaskName $Paths.Scope);Preserved=@((Get-Policy $Paths).names).Count;Storage=$Paths.Home}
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
if ($Action -eq 'SelfTest') { Invoke-SelfTest; return }
$scopes = if ($Scope -eq 'Both') { @('Personal','Public') } else { @($Scope) }
if ($Scope -eq 'Both' -and $Action -in @('Restore','Allow','UninstallDialog')) { throw 'Choose Personal or Public for this action.' }
# Elevate only the protected Public copy, not a user-writable script.
if ($Action -eq 'UninstallDialog' -and $Scope -eq 'Public' -and -not $isAdmin) {
    $expected = Join-Path (Get-Paths 'Public').Home 'DesktopShortcutCleaner.ps1'
    if ($PSCommandPath -ine $expected) { throw 'Use Installed Apps or Administrator PowerShell for Public uninstall.' }
    Assert-SafeFolder (Split-Path -Parent $expected)
    $item = Get-Item -LiteralPath $expected -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unsafe uninstaller location.' }
    Start-Process -FilePath $winPS -Verb RunAs -ArgumentList ('-NoLogo -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "{0}" -Action UninstallDialog -Scope Public' -f $expected) -Wait -WindowStyle Hidden
    return
}
if ($scopes -contains 'Public' -and $Action -ne 'Report' -and -not $isAdmin) { throw 'Public operations require Administrator PowerShell. Personal operations must run as the intended user.' }
foreach ($which in $scopes) {
    $paths = Get-Paths $which
    switch ($Action) {
        'Install' { Install-Cleaner $paths }
        'Report' { Invoke-Scan $paths $false }
        'Clean' { Invoke-Scan $paths $true }
        'Allow' { Add-Allow $paths $Name }
        'Restore' { Restore-Shortcut $paths $ArchiveId }
        'Uninstall' { Uninstall-Cleaner $paths $UninstallMode }
        'UninstallDialog' { Show-UninstallDialog $paths }
    }
}
