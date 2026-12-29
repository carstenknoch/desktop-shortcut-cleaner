# SPDX-License-Identifier: MIT
# Isolated installer/upgrade/config regression; no live Desktop, task or cleaner data.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$p=Join-Path $PSScriptRoot 'DesktopShortcutCleaner.ps1'
$tokens=$null;$parseErrors=$null
$ast=[System.Management.Automation.Language.Parser]::ParseFile($p,[ref]$tokens,[ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
$defs=$ast.FindAll({param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst]},$false)
foreach($def in $defs){. ([scriptblock]::Create($def.Extent.Text))}
$identity=[Security.Principal.WindowsIdentity]::GetCurrent()
$version='1.1.0';$winPS=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$isAdmin=$true # Test-only, no actual elevation.
$root=Join-Path $env:TEMP ('DSC-110-Simple-Install-Test-'+[guid]::NewGuid());New-SafeFolder $root
$regBase='HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\DesktopShortcutCleaner-Test-'+[guid]::NewGuid()
$script:registeredScopes=@()
function Register-CleanerTask($Paths){$script:registeredScopes += $Paths.Scope}
function Get-UninstallKey([string]$Which){"$regBase-$Which"}
function Assert([bool]$condition,[string]$message){if(-not $condition){throw $message}}
function New-Fixture([string]$Name,[string]$Scope){
    $r=Join-Path $root $Name;New-SafeFolder $r
    $d=Join-Path $r 'Desktop';New-SafeFolder $d
    $h=Join-Path $r 'Data'
    $app=Join-Path $r 'TestApp.exe';[IO.File]::WriteAllText($app,'fixture only')
    $doc=Join-Path $d 'document.txt';[IO.File]::WriteAllText($doc,'retain')
    $sh=New-Object -ComObject WScript.Shell
    try {
        New-TestLink $sh (Join-Path $d 'test1.lnk') $app
        New-TestLink $sh (Join-Path $d 'test2.lnk') $app
        New-TestLink $sh (Join-Path $d 'test3.lnk') $app
        New-TestLink $sh (Join-Path $d 'Document.lnk') $doc
        New-TestLink $sh (Join-Path $d 'System.lnk') (Join-Path $env:SystemRoot 'explorer.exe')
        [IO.File]::WriteAllText((Join-Path $d 'website.url'),'[InternetShortcut]')
    } finally {[void][Runtime.InteropServices.Marshal]::ReleaseComObject($sh)}
    [pscustomobject]@{Desktop=$d;Home=$h;Scope=$Scope;App=$app}
}
try {
    $personal=New-Fixture 'Personal' 'Personal'
    $public=New-Fixture 'Public' 'Public'
    $plans=@((Get-InstallPlan $personal $false),(Get-InstallPlan $public $false))
    $rows=@(Get-InstallRows $plans)
    Assert ($rows.Count -eq 6 -and @($rows|Where-Object Keep).Count -eq 6) 'Initial inventory/conservative selected defaults not correct.'
    Assert (@($plans|Where-Object {$_.Inventory.Excluded -eq 2}).Count -eq 2) 'Unsupported shortcut count incorrect.'
    $ui=New-InstallForm $plans $rows
    try {
        Assert ($ui.Grid.Rows.Count -eq 6 -and $ui.Grid.Columns[0].HeaderText -eq 'Keep') 'UI inventory/checkbox incorrect.'
        Assert ($ui.Cancel.DialogResult -eq [Windows.Forms.DialogResult]::Cancel -and $ui.Next.Text -eq 'Install' -and $ui.Next.DialogResult -eq [Windows.Forms.DialogResult]::OK) 'Install/Cancel controls invalid.'
        Assert ($ui.Intro.Text -like '*On uninstall you can discard them permanently or restore shortcuts to applications that are still installed.*') 'Permanent-delete message missing.'
        Assert (-not (Test-Path -LiteralPath $personal.Home) -and -not (Test-Path -LiteralPath $public.Home)) 'Form creation modified installation.'
        Set-InstallSelections $plans $rows
        Assert (@($plans|ForEach-Object ToQuarantine).Count -eq 0) 'All-selected must keep all current app shortcuts.'
        foreach($row in $ui.Grid.Rows){$row.Cells[0].Value=$false}
        Read-InstallSelections $ui;Set-InstallSelections $plans $rows
        Assert (@($plans|ForEach-Object ToQuarantine).Count -eq 6) 'All-unchecked must quarantine all eligible shortcuts.'
        foreach($row in $ui.Grid.Rows){if($row.Tag.Name -eq 'test1.lnk'){$row.Cells[0].Value=$true}}
        Read-InstallSelections $ui;Set-InstallSelections $plans $rows
        Assert (@($plans|ForEach-Object ToQuarantine).Count -eq 4) 'Keep selections not read.'
    } finally {$ui.Form.Dispose()}
    # Actual cancellation branch is tested by simulating Cancel, not displaying a window.
    $cancelDef=($defs|Where-Object Name -eq 'Show-InstallSelection').Extent.Text
    $cancelDef=$cancelDef.Replace('function Show-InstallSelection(','function Test-CancelInstall(').Replace('if ($ui.Form.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return $false }','return $false')
    . ([scriptblock]::Create($cancelDef))
    Assert (-not (Test-CancelInstall $plans)) 'Cancel did not return false.'
    Assert (-not (Test-Path -LiteralPath $personal.Home) -and -not (Test-Path -LiteralPath $public.Home)) 'Cancel modified installation.'
    foreach($plan in $plans){Assert-InstallPlanCurrent $plan}
    # Race protection before installation; restrict first cleanup to previously selected files.
    $late=Join-Path $personal.Desktop 'Late.lnk'
    $shell=New-Object -ComObject WScript.Shell
    try{New-TestLink $shell $late $personal.App}finally{[void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)}
    $failed=$false;try{Assert-InstallPlanCurrent $plans[0]}catch{$failed=$true}
    Assert $failed 'Inventory change during setup not rejected.'
    foreach($plan in $plans){
        $paths=$plan.Paths
        $hash=(Get-FileHash -LiteralPath (Join-Path $paths.Desktop 'test2.lnk')).Hash
        $result=Install-Cleaner $plan $p
        Assert ($result.Quarantined -eq 2 -and $result.Preserved -eq 1) 'First install did not quarantine only unchecked app shortcuts.'
        Assert (-not (Test-Path -LiteralPath (Join-Path $paths.Desktop 'test2.lnk')) -and -not (Test-Path -LiteralPath (Join-Path $paths.Desktop 'test3.lnk'))) 'Unchecked shortcuts remained.'
        foreach($name in @('test1.lnk','Document.lnk','System.lnk','document.txt','website.url')){Assert (Test-Path -LiteralPath (Join-Path $paths.Desktop $name)) "Protected or unsupported file missing: $name"}
        $archives=@(Get-ArchiveInventory $paths)
        Assert ($archives.Count -eq 2) 'Quarantine inventory wrong.'
        $a=($archives|Where-Object Name -eq 'test2.lnk').ArchiveId
        Assert ((Get-FileHash -LiteralPath (Join-Path $paths.Home "Quarantine\$a\shortcut.lnk")).Hash -eq $hash) 'Quarantine bytes differ.'
        $reg=Get-ItemProperty -LiteralPath (Get-UninstallKey $paths.Scope)
        Assert ($reg.DisplayVersion -eq '1.1.0' -and $reg.UninstallString -like "*-Action Uninstall -Scope $($paths.Scope) -UninstallDialog") 'Installed Apps uninstall entry wrong.'
        Assert ((Get-FileHash -LiteralPath (Join-Path $paths.Home 'DesktopShortcutCleaner.ps1')).Hash -eq (Get-FileHash -LiteralPath $p).Hash) 'Installed copy differs.'
        Assert (@((Get-Policy $paths).names).Count -eq 1 -and (Get-Policy $paths).names[0] -eq 'test1.lnk') 'Saved list differs from selections.'
    }
    Assert ($script:registeredScopes.Count -eq 2 -and $script:registeredScopes -contains 'Public' -and $script:registeredScopes -contains 'Personal') 'Both task registrations not called.'
    Assert (Test-Path -LiteralPath $late) 'Unapproved late arrival moved during initial install.'
    # Ordinary upgrade never opens the dialog or edits the policy / existing archive.
    $before=(Get-FileHash -LiteralPath (Join-Path $personal.Home 'allowlist.json')).Hash
    $up=Get-InstallPlan $personal $false
    Assert ($up.Existing -and -not $up.Selection -and @(Get-InstallRows @($up)).Count -eq 0) 'Upgrade unexpectedly requests selection.'
    Assert-InstallPlanCurrent $up
    $result=Install-Cleaner $up $p
    Assert ($result.Quarantined -eq 0 -and (Test-Path -LiteralPath $late) -and (Get-FileHash -LiteralPath (Join-Path $personal.Home 'allowlist.json')).Hash -eq $before) 'Upgrade rewrote policy or ran first cleanup.'
    # A later application update recreates test2: the normal scanner removes it again.
    $old=@(Get-ArchiveInventory $personal | Where-Object Name -eq 'test2.lnk')[0]
    Copy-Item -LiteralPath (Join-Path $personal.Home "Quarantine\$($old.ArchiveId)\shortcut.lnk") -Destination (Join-Path $personal.Desktop 'test2.lnk')
    $scan=Invoke-Scan $personal $true
    Assert ($scan.Quarantined -eq 2 -and -not (Test-Path -LiteralPath (Join-Path $personal.Desktop 'test2.lnk')) -and -not (Test-Path -LiteralPath $late)) 'Later unprotected app shortcuts were not quarantined.'
    $archives=@(Get-ArchiveInventory $personal)
    Assert (@($archives|Where-Object Name -eq 'test2.lnk').Count -eq 1) 'Identical copy was not merged.'
    Assert ((Get-Content -LiteralPath (Join-Path $personal.Home 'events.jsonl') | ForEach-Object {$_|ConvertFrom-Json} | Where-Object event -eq 'duplicate-quarantined').id -eq $old.ArchiveId) 'Duplicate log did not reference preserved copy.'
    $shell=New-Object -ComObject WScript.Shell
    try{$lnk=$shell.CreateShortcut((Join-Path $personal.Desktop 'test2.lnk'));$lnk.TargetPath=$personal.App;$lnk.Arguments='--test-distinct';$lnk.Save()}finally{[void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)}
    Assert ((Invoke-Scan $personal $true).Quarantined -eq 1) 'Distinct recreation not quarantined.'
    Assert (@(Get-ArchiveInventory $personal|Where-Object Name -eq 'test2.lnk').Count -eq 2) 'Distinct copy not preserved.'
    # Manual configuration edits use the actual schema. Invalid JSON or names
    # must cause the scan to stop, not treat the list as an empty allowlist.
    $policyPath=Join-Path $personal.Home 'allowlist.json'
    $original=[IO.File]::ReadAllText($policyPath)
    $shell=New-Object -ComObject WScript.Shell
    try{New-TestLink $shell (Join-Path $personal.Desktop 'Manual.lnk') $personal.App}finally{[void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)}
    foreach($bad in @('{invalid','{"schema":1,"names":null}','{"schema":1,"names":"test1.lnk"}','{"schema":1,"names":["..\\unsafe.lnk"]}','{"schema":1,"names":[42]}')){
        [IO.File]::WriteAllText($policyPath,$bad);$failed=$false
        try{[void](Invoke-Scan $personal $true)}catch{$failed=$true}
        Assert ($failed -and (Test-Path -LiteralPath (Join-Path $personal.Desktop 'Manual.lnk'))) 'Invalid config did not fail safely.'
    }
    [IO.File]::WriteAllText($policyPath,'{"schema":1,"names":["test1.lnk","Manual.lnk"]}')
    Assert ((Invoke-Scan $personal $true).Quarantined -eq 0) 'Manually protected shortcut was moved.'
    # Existing config intact on normal upgrade; new scope alone still needs selection.
    $newScope=New-Fixture 'NewScope' 'Public'
    $mixed=@((Get-InstallPlan $personal $false),(Get-InstallPlan $newScope $false))
    Assert (@(Get-InstallRows $mixed).Count -eq 3 -and @($mixed|Where-Object Selection).Count -eq 1) 'Mixed scope install not isolated.'
    $headless=New-Fixture 'Unattended' 'Personal'
    $headlessPlan=Get-InstallPlan $headless $true
    Assert (-not $headlessPlan.Selection -and $headlessPlan.Desired.names.Count -eq 5) 'Unattended fresh baseline not preserved.'
    $failed=$false;try{Assert-InstallIdentity 'S-1-5-18'}catch{$failed=$true}
    Assert $failed 'Mismatched expected identity not rejected.'
    "PASS: one form, approved message, conservative defaults, selected/unselected and cancel, two scope install/registry, unsupported files unaffected, byte-exact quarantine, same-policy upgrade, later recreation, invalid-config safety, manual Keep list, mixed scope and unattended baseline, identity guard. Fixtures retained: $root"
} finally {
    foreach($scope in @('Personal','Public')){
        $key=Get-UninstallKey $scope
        if(Test-Path -LiteralPath $key){Remove-Item -LiteralPath $key -Force}
    }
}
