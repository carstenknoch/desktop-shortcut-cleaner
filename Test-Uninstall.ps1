
$ErrorActionPreference='Stop'
$p=Join-Path $PSScriptRoot 'DesktopShortcutCleaner.ps1'
$ast=[System.Management.Automation.Language.Parser]::ParseFile($p,[ref]$null,[ref]$null)
$defs=$ast.FindAll({param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst]},$false)
foreach($def in $defs){. ([scriptblock]::Create($def.Extent.Text))}
$identity=[Security.Principal.WindowsIdentity]::GetCurrent()
$version='1.0.3'; $winPS=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$root=Join-Path $env:TEMP ('DSC-103-Test-'+[guid]::NewGuid()); New-SafeFolder $root
function New-Fixture([string]$name){
    $r=Join-Path $root $name; New-SafeFolder $r
    $d=Join-Path $r 'Desktop';$h=Join-Path $r 'Data';New-SafeFolder $d;New-SafeFolder $h
    $paths=[pscustomobject]@{Desktop=$d;Home=$h;Scope='Personal'}
    Write-Policy $paths ([pscustomobject]@{schema=1;names=@()})
    [IO.File]::WriteAllText((Join-Path $h 'DesktopShortcutCleaner.ps1'),'test program')
    [IO.File]::WriteAllText((Join-Path $r 'Synthetic.exe'),'test only')
    $shell=New-Object -ComObject WScript.Shell
    try{New-TestLink $shell (Join-Path $d 'Test.lnk') (Join-Path $r 'Synthetic.exe')}finally{[void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)}
    $hash=(Get-FileHash -LiteralPath (Join-Path $d 'Test.lnk')).Hash
    $result=Invoke-Scan $paths $true
    if($result.Quarantined -ne 1){throw 'Quarantine fixture failed.'}
    [pscustomobject]@{Paths=$paths;Hash=$hash;Archive=(Get-ChildItem -LiteralPath (Join-Path $h 'Quarantine') -Directory).FullName}
}
function Assert([bool]$condition,[string]$message){if(-not $condition){throw $message}}
$keep=New-Fixture 'Keep'; Remove-CleanerStorage $keep.Paths 'Keep'
Assert (-not (Test-Path -LiteralPath (Join-Path $keep.Paths.Home 'DesktopShortcutCleaner.ps1'))) 'Program remains.'
Assert ((Get-FileHash -LiteralPath (Join-Path $keep.Archive 'shortcut.lnk')).Hash -eq $keep.Hash) 'Keep changed archive.'
$restore=New-Fixture 'Restore';Remove-CleanerStorage $restore.Paths 'Restore'
Assert (-not (Test-Path -LiteralPath $restore.Paths.Home)) 'Restore did not remove data.'
Assert ((Get-FileHash -LiteralPath (Join-Path $restore.Paths.Desktop 'Test.lnk')).Hash -eq $restore.Hash) 'Restore changed shortcut.'
$purge=New-Fixture 'Purge';Remove-CleanerStorage $purge.Paths 'Purge'
Assert (-not (Test-Path -LiteralPath $purge.Paths.Home)) 'Purge did not remove data.'
Assert (-not (Test-Path -LiteralPath (Join-Path $purge.Paths.Desktop 'Test.lnk'))) 'Purge restored shortcut.'
$collision=New-Fixture 'Collision';[IO.File]::WriteAllText((Join-Path $collision.Paths.Desktop 'Test.lnk'),'do not overwrite')
$failed=$false;try{Remove-CleanerStorage $collision.Paths 'Restore'}catch{$failed=$true}
Assert $failed 'Collision accepted.'
Assert ((Get-Content -LiteralPath (Join-Path $collision.Paths.Desktop 'Test.lnk') -Raw) -eq 'do not overwrite') 'Collision overwritten.'
Assert ((Get-FileHash -LiteralPath (Join-Path $collision.Archive 'shortcut.lnk')).Hash -eq $collision.Hash) 'Collision archive lost.'
$prior=New-Fixture 'PriorRestore';Restore-Shortcut $prior.Paths (Split-Path -Leaf $prior.Archive);Remove-CleanerStorage $prior.Paths 'Restore'
Assert (-not (Test-Path -LiteralPath $prior.Paths.Home)) 'Prior restored data remains.'
$unknown=New-Fixture 'Unknown';[IO.File]::WriteAllText((Join-Path $unknown.Paths.Home 'unexpected.txt'),'retain')
$failed=$false;try{Remove-CleanerStorage $unknown.Paths 'Restore'}catch{$failed=$true}
Assert $failed 'Unknown file not detected.'
Assert (Test-Path -LiteralPath (Join-Path $unknown.Paths.Home 'unexpected.txt')) 'Unexpected file removed.'
$junction=New-Fixture 'Junction';$outside=Join-Path $root 'Outside';New-SafeFolder $outside;[IO.File]::WriteAllText((Join-Path $outside 'marker.txt'),'keep')
New-Item -ItemType Junction -Path (Join-Path $junction.Paths.Home 'DoNotFollow') -Target $outside | Out-Null
$failed=$false;try{Remove-CleanerStorage $junction.Paths 'Purge'}catch{$failed=$true}
Assert $failed 'Junction not rejected.'
Assert (Test-Path -LiteralPath (Join-Path $outside 'marker.txt')) 'Junction target removed.'
# Create a genuine test-only task using the same removal function.
$testTask='Desktop Shortcut Cleaner synthetic test '+[guid]::NewGuid()
function Get-TaskName([string]$Which){$testTask}
$s=New-Object -ComObject Schedule.Service;$s.Connect();$f=$s.GetFolder('\')
$t=$s.NewTask(0);$t.Principal.UserId=$identity.Name;$t.Principal.LogonType=3;$t.Settings.Enabled=$false
$a=$t.Actions.Create(0);$a.Path=$winPS;$a.Arguments='-NoProfile -Command "exit 0"'
[void]$f.RegisterTaskDefinition($testTask,$t,6,$identity.Name,$null,3,$null)
Remove-CleanerTask 'Personal'
Assert (@($f.GetTasks(0) | Where-Object Name -eq $testTask).Count -eq 0) 'Test task not removed.'
Remove-CleanerTask 'Personal'
# Create an isolated real Installed Apps Registry entry under a unique key.
$testKey='HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\DesktopShortcutCleaner-Synthetic-'+[guid]::NewGuid()
function Get-UninstallKey([string]$Which){$testKey}
Register-UninstallEntry $keep.Paths
$reg=Get-ItemProperty -LiteralPath $testKey
Assert ($reg.DisplayVersion -eq '1.0.3' -and $reg.Publisher -eq 'Ember Ash' -and $reg.UninstallString -like '*-Action UninstallDialog -Scope Personal') 'Registration invalid.'
Remove-Item -LiteralPath $testKey -Force
# Validate the actual WinForms controls without displaying or uninstalling anything.
$gui=($defs|Where-Object Name -eq 'Show-UninstallDialog').Extent.Text
$gui=$gui.Replace('if ($form.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return }','Assert ($buttons.Count -eq 3 -and $buttons[0].Checked -and $form.CancelButton.Text -eq "Cancel") "Dialog layout failed."; return')
. ([scriptblock]::Create($gui))
Show-UninstallDialog $keep.Paths
"PASS: Keep, Restore, Purge, collision, prior restoration, unexpected files, junction, genuine test task removal/idempotence, registry and WinForms controls. Fixtures retained: $root"
