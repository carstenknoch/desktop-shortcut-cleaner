# SPDX-License-Identifier: MIT
# Genuine test-only scheduled tasks, synthetic storage and Installed Apps entries.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$p=Join-Path $PSScriptRoot 'DesktopShortcutCleaner.ps1'
$tokens=$null;$errors=$null
$ast=[System.Management.Automation.Language.Parser]::ParseFile($p,[ref]$tokens,[ref]$errors)
if($errors.Count){throw ($errors|Out-String)}
$defs=$ast.FindAll({param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst]},$false)
foreach($def in $defs){. ([scriptblock]::Create($def.Extent.Text))}
$identity=[Security.Principal.WindowsIdentity]::GetCurrent()
$version='1.1.0';$winPS=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$root=Join-Path $env:TEMP ('DSC-110-Simple-Uninstall-Test-'+[guid]::NewGuid());New-SafeFolder $root
$script:token=[guid]::NewGuid().ToString()
$script:taskBase='Desktop Shortcut Cleaner uninstall test '+$script:token
$script:keyBase='HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\DesktopShortcutCleaner-Test-'+$script:token
function Get-TaskName([string]$Which){"$script:taskBase $Which"}
function Get-UninstallKey([string]$Which){"$script:keyBase-$Which"}
function Assert([bool]$condition,[string]$message){if(-not $condition){throw $message}}
$svc=New-Object -ComObject Schedule.Service;$svc.Connect();$folder=$svc.GetFolder('\')
function New-DisabledTestTask([string]$Scope){
    $t=$svc.NewTask(0);$t.Principal.UserId=$identity.Name;$t.Principal.LogonType=3;$t.Settings.Enabled=$false
    $a=$t.Actions.Create(0);$a.Path=$winPS;$a.Arguments='-NoProfile -Command "exit 0"'
    [void]$folder.RegisterTaskDefinition((Get-TaskName $Scope),$t,6,$identity.Name,$null,3,$null)
}
function Test-TaskExists([string]$Scope){
    return @($folder.GetTasks(0)|Where-Object Name -eq (Get-TaskName $Scope)).Count -eq 1
}
function New-Fixture([string]$Scope){
    $r=Join-Path $root $Scope;New-SafeFolder $r
    $d=Join-Path $r 'Desktop';$h=Join-Path $r 'Data';New-SafeFolder $d;New-SafeFolder $h
    $paths=[pscustomobject]@{Desktop=$d;Home=$h;Scope=$Scope}
    Write-Policy $paths ([pscustomobject]@{schema=1;names=@('Keep.lnk')})
    [IO.File]::WriteAllText((Join-Path $h 'DesktopShortcutCleaner.ps1'),'test program')
    [IO.File]::WriteAllText((Join-Path $h 'DesktopShortcutCleanerLauncher.exe'),'obsolete program fixture')
    [IO.File]::WriteAllText((Join-Path $h 'test-extra.txt'),'dedicated data fixture')
    [IO.File]::WriteAllText((Join-Path $r 'Synthetic.exe'),'test only')
    [IO.File]::WriteAllText((Join-Path $d 'document.txt'),'retain outside dedicated storage')
    $shell=New-Object -ComObject WScript.Shell
    try{
        New-TestLink $shell (Join-Path $d 'Test.lnk') (Join-Path $r 'Synthetic.exe')
        New-TestLink $shell (Join-Path $d 'Keep.lnk') (Join-Path $r 'Synthetic.exe')
    }finally{[void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)}
    $hash=(Get-FileHash -LiteralPath (Join-Path $d 'Test.lnk')).Hash
    Assert ((Invoke-Scan $paths $true).Quarantined -eq 1) 'Quarantine fixture failed.'
    $archive=@(Get-ArchiveInventory $paths)
    Assert ($archive.Count -eq 1 -and (Get-FileHash -LiteralPath (Join-Path $h "Quarantine\$($archive[0].ArchiveId)\shortcut.lnk")).Hash -eq $hash) 'Archive fixture differs.'
    New-DisabledTestTask $Scope
    Register-UninstallEntry $paths
    Assert (Test-TaskExists $Scope) 'Synthetic task missing.'
    $reg=Get-ItemProperty -LiteralPath (Get-UninstallKey $Scope)
    Assert ($reg.DisplayVersion -eq '1.1.0' -and $reg.UninstallString -like "*-Action Uninstall -Scope $Scope -UninstallDialog") 'Installed Apps entry wrong.'
    return $paths
}
try {
    # Public-style fixture deliberately contains an unsafe junction. Uninstall
    # must stop before task removal and preserve the outside target and archives.
    $public=New-Fixture 'Public'
    $outside=Join-Path $root 'Outside';New-SafeFolder $outside
    $marker=Join-Path $outside 'marker.txt';[IO.File]::WriteAllText($marker,'do not delete')
    $junction=Join-Path $public.Home 'DoNotFollow'
    New-Item -ItemType Junction -Path $junction -Target $outside|Out-Null
    $failed=$false;try{[void](Uninstall-Cleaner $public)}catch{$failed=$true}
    Assert ($failed -and (Test-TaskExists 'Public') -and (Test-Path -LiteralPath (Get-UninstallKey 'Public')) -and (Test-Path -LiteralPath $marker) -and @(Get-ArchiveInventory $public).Count -eq 1) 'Unsafe tree not refused before task/entry removal.'
    $j = Get-Item -LiteralPath $junction -Force
    Assert (($j.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $j.LinkType -eq "Junction" -and $j.FullName -eq (Join-Path $public.Home "DoNotFollow")) "Fixture is not the intended junction."
    [IO.Directory]::Delete($junction,$false) # Delete the verified junction itself, never recurse.
    Assert (Test-Path -LiteralPath $marker) 'Junction target was affected.'
    $personal=New-Fixture 'Personal'
    foreach($paths in @($personal,$public)){
        $scope=$paths.Scope
        [void](Uninstall-Cleaner $paths)
        Assert (-not (Test-Path -LiteralPath $paths.Home) -and -not (Test-TaskExists $scope) -and -not (Test-Path -LiteralPath (Get-UninstallKey $scope))) 'Uninstall left data, task or entry.'
        Assert (-not (Test-Path -LiteralPath (Join-Path $paths.Desktop 'Test.lnk'))) 'Uninstall restored the quarantined shortcut.'
        foreach($name in @('Keep.lnk','document.txt')){Assert (Test-Path -LiteralPath (Join-Path $paths.Desktop $name)) 'Uninstall changed an existing Desktop file.'}
        [void](Uninstall-Cleaner $paths) # Idempotency.
    }
    Assert (Test-Path -LiteralPath $marker) 'Outside directory was affected.'
    # Actual restore-and-uninstall with most recent valid version, obsolete target,
    # destination collision, individual target validation, and no overwrite.
    $paths=New-Fixture 'PersonalRestore'
    $target=Join-Path (Split-Path $paths.Desktop -Parent) 'Synthetic.exe'
    $obsolete=Join-Path (Split-Path $paths.Desktop -Parent) 'Missing.exe'
    [IO.File]::WriteAllText($obsolete,'temporary soon removed')
    $sh=New-Object -ComObject WScript.Shell
    try{
        $new=$sh.CreateShortcut((Join-Path $paths.Desktop 'Test.lnk'));$new.TargetPath=$target;$new.Arguments='--latest';$new.Save()
        New-TestLink $sh (Join-Path $paths.Desktop 'Dead.lnk') $obsolete
        New-TestLink $sh (Join-Path $paths.Desktop 'Collision.lnk') $target
        New-TestLink $sh (Join-Path $paths.Desktop 'Individual.lnk') $target
    }finally{[void][Runtime.InteropServices.Marshal]::ReleaseComObject($sh)}
    $latestHash=(Get-FileHash -LiteralPath (Join-Path $paths.Desktop 'Test.lnk')).Hash
    Assert ((Invoke-Scan $paths $true).Quarantined -eq 4) 'Restore fixtures not quarantined.'
    Remove-Item -LiteralPath $obsolete
    $dead=@(Get-ArchiveInventory $paths|Where-Object Name -eq 'Dead.lnk')[0]
    $policyHash=(Get-FileHash -LiteralPath (Join-Path $paths.Home 'allowlist.json')).Hash
    $failed=$false;try{Restore-Shortcut $paths $dead.ArchiveId}catch{$failed=$true}
    Assert ($failed -and -not (Test-Path -LiteralPath (Join-Path $paths.Desktop 'Dead.lnk')) -and (Get-FileHash -LiteralPath (Join-Path $paths.Home 'allowlist.json')).Hash -eq $policyHash) 'Obsolete individual restore changed desktop/policy.'
    $individual=@(Get-ArchiveInventory $paths|Where-Object Name -eq 'Individual.lnk')[0]
    Restore-Shortcut $paths $individual.ArchiveId
    Assert ((Get-Policy $paths).names -contains 'Individual.lnk') 'Individual restore did not protect.'
    $sh=New-Object -ComObject WScript.Shell
    try{New-TestLink $sh (Join-Path $paths.Desktop 'Collision.lnk') $target}finally{[void][Runtime.InteropServices.Marshal]::ReleaseComObject($sh)}
    $collisionHash=(Get-FileHash -LiteralPath (Join-Path $paths.Desktop 'Collision.lnk')).Hash
    $ui=New-UninstallForm
    try{
        Assert ($ui.Form.AcceptButton -eq $ui.Plain -and $ui.Restore.Text -eq 'Restore shortcuts and uninstall' -and $ui.Cancel.DialogResult -eq [Windows.Forms.DialogResult]::Cancel) 'Uninstall choices incorrect.'
    }finally{$ui.Form.Dispose()}
    [void](Uninstall-Cleaner $paths $true)
    Assert (-not (Test-Path -LiteralPath $paths.Home) -and -not (Test-TaskExists $paths.Scope) -and -not (Test-Path -LiteralPath (Get-UninstallKey $paths.Scope))) 'Restore uninstall left storage/task/entry.'
    Assert ((Get-FileHash -LiteralPath (Join-Path $paths.Desktop 'Test.lnk')).Hash -eq $latestHash) 'Most recent valid version not restored.'
    Assert ((Get-FileHash -LiteralPath (Join-Path $paths.Desktop 'Collision.lnk')).Hash -eq $collisionHash) 'Collision overwritten.'
    Assert (-not (Test-Path -LiteralPath (Join-Path $paths.Desktop 'Dead.lnk'))) 'Dead target restored.'
    Assert (Test-Path -LiteralPath (Join-Path $paths.Desktop 'Individual.lnk')) 'Individual restore lost.'

    "PASS: restore-on-uninstall, target guard, collision and latest version; actual Uninstall-Cleaner removes both isolated disabled tasks, Installed Apps entries and entire storage (program, protected names, logs, archives, obsolete launcher and extra data); no restoration, outside Desktop files preserved, reparse point refusal before task deletion, idempotency. Fixtures retained: $root"
} finally {
    foreach($scope in @('Personal','Public','PersonalRestore')){
        if(Test-TaskExists $scope){$folder.DeleteTask((Get-TaskName $scope),0)}
        $key=Get-UninstallKey $scope
        if(Test-Path -LiteralPath $key){Remove-Item -LiteralPath $key -Force}
    }
}
