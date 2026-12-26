# Desktop Shortcut Cleaner, v1.0.1
# SPDX-License-Identifier: MIT
# Author: Ember Ash
# Run in Windows PowerShell 5.1 or later. Only application .lnk files are eligible.
[CmdletBinding()]
param(
    [ValidateSet('Install','Report','Clean','Allow','Restore','Uninstall','SelfTest')]
    [string]$Action = 'Report',
    [ValidateSet('Personal','Public','Both')]
    [string]$Scope = 'Personal',
    [string]$Name,
    [string]$ArchiveId
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
$isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$version = '1.0.1'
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
    $m = Get-Content -LiteralPath (Join-Path $folder 'metadata.json') -Raw | ConvertFrom-Json
    if ($m.schema -ne 1 -or $m.scope -ne $Paths.Scope) { throw 'Invalid quarantine metadata.' }
    Assert-Leaf $m.name
    if ([IO.Path]::GetExtension($m.name) -ine '.lnk') { throw 'Not a shortcut.' }
    $src = Join-Path $folder 'shortcut.lnk'
    $dest = Join-Path $Paths.Desktop $m.name
    if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { throw 'No archived shortcut found.' }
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
function Install-WindowlessLauncher($Paths) {
    # Compile a tiny GUI-subsystem .NET Framework launcher on this computer.
    # The launcher starts Windows PowerShell without allocating a console.
    if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Run the installer using powershell.exe (Windows PowerShell 5.1).' }
    $source = @"
using System;
using System.Diagnostics;
using System.IO;
public static class DesktopShortcutCleanerLauncher
{
    [STAThread]
    public static int Main(string[] args)
    {
        try
        {
            if (args.Length != 1 || (args[0] != "Personal" && args[0] != "Public"))
                return 2;
            string root = AppDomain.CurrentDomain.BaseDirectory;
            string script = Path.Combine(root, "DesktopShortcutCleaner.ps1");
            string powershell = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),
                @"WindowsPowerShell\v1.0\powershell.exe");
            ProcessStartInfo start = new ProcessStartInfo();
            start.FileName = powershell;
            start.Arguments = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" +
                script + "\" -Action Clean -Scope " + args[0];
            start.WorkingDirectory = root;
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            using (Process process = Process.Start(start))
            {
                if (process == null) return 101;
                process.WaitForExit();
                return process.ExitCode;
            }
        }
        catch { return 101; }
    }
}
"@
    $temporary = Join-Path $Paths.Home ('launcher-' + [guid]::NewGuid().ToString() + '.exe')
    Add-Type -TypeDefinition $source -Language CSharp -OutputType WindowsApplication -OutputAssembly $temporary -ErrorAction Stop
    # PE subsystem 2 = Windows GUI, not console. Fail closed if compilation differs.
    $pe = [IO.File]::ReadAllBytes($temporary)
    $offset = [BitConverter]::ToInt32($pe,60)
    if ($offset -lt 0 -or $offset + 92 -gt $pe.Length -or [BitConverter]::ToUInt16($pe,$offset+24+68) -ne 2) { throw 'Launcher did not compile as a Windows GUI application.' }
    Move-Item -LiteralPath $temporary -Destination (Join-Path $Paths.Home 'DesktopShortcutCleanerLauncher.exe') -Force
}
function Register-CleanerTask($Paths) {
    $service = New-Object -ComObject 'Schedule.Service'
    $service.Connect()
    $folder = $service.GetFolder('\')
    $task = $service.NewTask(0)
    $task.RegistrationInfo.Description = 'Quarantine new application shortcuts on sign-in and workstation unlock; no polling.'
    $task.Principal.UserId = $identity.Name
    $task.Principal.LogonType = 3 # TASK_LOGON_INTERACTIVE_TOKEN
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
    $exec.Path = Join-Path $Paths.Home 'DesktopShortcutCleanerLauncher.exe'
    $exec.Arguments = $Paths.Scope
    $exec.WorkingDirectory = $Paths.Home
    [void]$folder.RegisterTaskDefinition((Get-TaskName $Paths.Scope),$task,6,$identity.Name,$null,3,$null)
}
function Install-Cleaner($Paths) {
    if ($Paths.Scope -eq 'Public' -and -not $isAdmin) { throw 'Public installation requires Administrator PowerShell.' }
    New-SafeFolder $Paths.Home
    $installed = Join-Path $Paths.Home 'DesktopShortcutCleaner.ps1'
    if ($PSCommandPath -ine $installed) { Copy-Item -LiteralPath $PSCommandPath -Destination $installed -Force }
    if (-not (Test-Path -LiteralPath (Join-Path $Paths.Home 'allowlist.json'))) {
        # Preserve all existing .lnk filenames, including intentionally created ones.
        $existing = @(Get-ChildItem -LiteralPath $Paths.Desktop -File -Force -Filter '*.lnk' | ForEach-Object Name)
        Write-Policy $Paths ([pscustomobject]@{schema=1;names=$existing})
    }
    New-SafeFolder (Join-Path $Paths.Home 'Quarantine')
    Install-WindowlessLauncher $Paths
    Register-CleanerTask $Paths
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
if ($Scope -eq 'Both' -and $Action -in @('Restore','Allow')) { throw 'Choose Personal or Public for this action.' }
if ($scopes -contains 'Public' -and $Action -ne 'Report' -and -not $isAdmin) { throw 'Public operations require Administrator PowerShell. Personal operations must run as the intended user.' }
foreach ($which in $scopes) {
    $paths = Get-Paths $which
    switch ($Action) {
        'Install' { Install-Cleaner $paths }
        'Report' { Invoke-Scan $paths $false }
        'Clean' { Invoke-Scan $paths $true }
        'Allow' { Add-Allow $paths $Name }
        'Restore' { Restore-Shortcut $paths $ArchiveId }
        'Uninstall' {
            $service = New-Object -ComObject 'Schedule.Service'
            $service.Connect()
            $folder = $service.GetFolder('\')
            try { $folder.DeleteTask((Get-TaskName $which),0) } catch { Write-Warning $_.Exception.Message }
            Write-Output "Task removed for $which. Configuration, script, logs and quarantine retained."
        }
    }
}
