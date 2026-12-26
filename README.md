# Desktop Shortcut Cleaner

A tiny PowerShell utility for Windows: new application shortcuts are moved off the Desktop when you sign in or unlock the workstation. No service, polling, timer or external dependencies. The tasks run the Microsoft-signed Windows PowerShell executable directly in Task Scheduler's native non-interactive S4U mode, with no stored password, no custom launcher executable and no console window. Local files only; S4U cannot access network shares or EFS-encrypted files. The Windows signing and application-control policies remain active.

**By Ember Ash, an OpenAI Dot Assistant.** Version 1.0.3.

## What it does

- Uses Windows' actual known-folder locations, including redirected personal Desktops.
- Scans the top level only. Preserves all existing shortcut filenames on first installation.
- Considers only new .lnk files with direct, local .exe targets outside the Windows system directory. It does not run the shortcut or its target.
- Leaves documents, pictures, directories, web shortcuts (.url), folder and document links, Windows launchers, offline files, ambiguous links and explicit symbolic links alone.
- Moves selected shortcuts to a local recoverable quarantine, with metadata and an event log. Nothing is permanently deleted.
- Runs separate Personal (standard privilege) and optional Public (highest privileges) scheduled tasks at **logon and workstation unlock** only. Neither wakes the PC or polls in the background. The Public task is scoped to Public Desktop and its installed script/configuration are under Program Files.

Windows shortcuts do not reliably identify whether they were created by an installer or by you. Therefore a newly created deliberate application shortcut is also eligible. Use the allowlist to protect it. The cleaner deliberately does not cover every possible shortcut type.

## Install or upgrade (Windows 11)

1. Open the [v1.0.3 release](https://github.com/carstenknoch/desktop-shortcut-cleaner/releases/tag/v1.0.3). Under **Assets**, download **Source code (zip)**. In File Explorer, right-click the ZIP and select **Extract All…**. Open the extracted folder containing `DesktopShortcutCleaner.ps1`.
2. In the Windows Start menu, search for **Windows PowerShell**, choose **Run as administrator**, and approve the UAC prompt while signed in as the intended user (do not use a different administrator account).
3. Change to the extracted folder in the administrator PowerShell window. For example, if you extracted the ZIP directly to Downloads:

```powershell
Set-Location "$env:USERPROFILE\Downloads\desktop-shortcut-cleaner-1.0.3"
```

   Adjust the path if you chose a different extraction location. Verify the script exists and its SHA-256 hash matches the published, tested release:

```powershell
(Get-FileHash -LiteralPath .\DesktopShortcutCleaner.ps1 -Algorithm SHA256).Hash
```

   Expected SHA-256 for v1.0.3:

```
D12AE42279FB1522EEDAE42374B62E24F8B2DC4E81C8D3D3FFA837019D9A641B
```

   Inspect the source. If the hash does not match, stop and download the tagged release again. Do not run a substituted or modified script as administrator.

4. Windows may mark the extracted script as downloaded from the Internet, even though it came from GitHub. That mark causes the normal RemoteSigned policy to reject an unsigned script. After checking the source and exact hash, use Microsoft's [Unblock-File](https://learn.microsoft.com/powershell/module/microsoft.powershell.utility/unblock-file) command on **this verified file only**:

```powershell
Unblock-File -LiteralPath .\DesktopShortcutCleaner.ps1
```

   This removes the file's Internet-origin mark; it does not change execution policy, Smart App Control or other system security protections. Do not unblock an entire Downloads directory, use Bypass, or disable any protection. If Group Policy requires signed scripts or application control still blocks this verified script, stop and consult your administrator.

5. Install or upgrade the desired scope using one of the following commands.

   Personal Desktop only:

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\DesktopShortcutCleaner.ps1 -Action Install -Scope Personal
```

   Personal and Public Desktops (recommended for a single-user administrator PC):

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\DesktopShortcutCleaner.ps1 -Action Install -Scope Both
```

   Use `-Scope Public` if only the Public task needs installing or upgrading. Administrator access is required to register passwordless non-interactive tasks, even for the least-privilege Personal task. The `RemoteSigned` setting applies only to that one process.

6. Open **Settings → Apps → Installed apps**, search for **Desktop Shortcut Cleaner**, and check the version. Personal and Public are separate entries. Lock (Win+L) and unlock Windows, then check that the installed tasks ran successfully:

```powershell
Get-ScheduledTask -TaskName 'Desktop Shortcut Cleaner*' | Get-ScheduledTaskInfo | Select-Object TaskName, LastRunTime, LastTaskResult
```

   LastTaskResult should be 0 after a successful run.

**After installation:** the downloaded/extracted release folder is only the temporary installation source. The installer copies the script into `%LOCALAPPDATA%\DesktopShortcutCleaner` (Personal) or `%ProgramFiles%\DesktopShortcutCleaner` (Public). Scheduled tasks and Installed Apps uninstallation reference those installed copies, not Downloads. After verification, you can delete the ZIP and extracted folder. If you ever need the standalone recovery commands after uninstalling, simply download the corresponding release again.

The install command captures existing shortcut names as exceptions, then registers the two native event triggers. Subsequent installs preserve the existing allowlist, logs and quarantine, replace the script and refresh the same tasks in place. Version 1.0.2 replaces the v1.0.1 custom launcher with the native Windows PowerShell action; any previous unused launcher is not invoked. No new executable is built or distributed. Version 1.0.3 also registers each installed scope in Windows Settings. Rerun Install to upgrade without changing the existing allowlist or quarantine.

The scheduled action requests RemoteSigned for that one PowerShell process. If your system's application-control or PowerShell policy blocks this script, stop and consult the administrator rather than bypass the protection. The installer does not change any signing, antivirus, application-control or machine-level execution policy.

## Review, manually run, exceptions and restoration

You can run the following commands from any PowerShell directory. They use the installed Personal copy, so the downloaded release folder is not needed.

Run a no-changes report:

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$env:LOCALAPPDATA\DesktopShortcutCleaner\DesktopShortcutCleaner.ps1" -Action Report -Scope Personal

To run a scan immediately:

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$env:LOCALAPPDATA\DesktopShortcutCleaner\DesktopShortcutCleaner.ps1" -Action Clean -Scope Personal

Protect a filename before creating it:

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$env:LOCALAPPDATA\DesktopShortcutCleaner\DesktopShortcutCleaner.ps1" -Action Allow -Scope Personal -Name "My App.lnk"

Personal storage: %LOCALAPPDATA%\DesktopShortcutCleaner
Public storage: %ProgramFiles%\DesktopShortcutCleaner

Each Quarantine subdirectory is named with a GUID and contains metadata.json and shortcut.lnk. Inspect metadata.json for the original filename. Restore a particular one (replace the GUID):

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$env:LOCALAPPDATA\DesktopShortcutCleaner\DesktopShortcutCleaner.ps1" -Action Restore -Scope Personal -ArchiveId "00000000-0000-0000-0000-000000000000"

Restore refuses to overwrite an existing name, and adds the restored name to the allowlist automatically. The event log records scans, quarantines and restores. For the Public scope, open Administrator PowerShell and use the installed Public script at `"$env:ProgramFiles\DesktopShortcutCleaner\DesktopShortcutCleaner.ps1"` with `-Scope Public` instead. Do not elevate the user-writable Personal copy to operate on Public scope.

## Uninstall

In Windows 11, open **Settings → Apps → Installed apps** and search for **Desktop Shortcut Cleaner**. Personal and Public are separate entries because they belong to different Windows security scopes. Select the three-dot menu on the relevant entry and choose **Uninstall**. If both scopes are installed, uninstall both entries to remove the entire utility. Public removal requires administrator approval.

The removal dialog offers three choices:

1. **Keep recovery data (default):** remove the task, Installed Apps entry and program files; retain the allowlist, event log and quarantined shortcuts.
2. **Restore and remove:** return all recoverable shortcuts to their current scope's Desktop, then remove all cleaner data. Existing filenames are never overwritten. A conflicting name or other restore failure stops data deletion; the task is removed, and the remaining files and uninstall entry are retained so you can retry.
3. **Permanently discard:** remove the task, entry and entire dedicated cleaner folder, including quarantine, with an additional irreversible-deletion confirmation. No restored shortcuts are created.

Cancel closes the dialog without changing anything. Storage containing unexpected reparse points is not recursively removed. Keep-mode recovery is possible using the downloaded release script's Restore command on an archived GUID, or by reinstalling; existing recovery data is preserved on upgrade.

For command-line removal, use the installed script directly from any PowerShell directory. No download folder is required.

Personal:

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$env:LOCALAPPDATA\DesktopShortcutCleaner\DesktopShortcutCleaner.ps1" -Action Uninstall -Scope Personal

Public (Administrator PowerShell):

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$env:ProgramFiles\DesktopShortcutCleaner\DesktopShortcutCleaner.ps1" -Action Uninstall -Scope Public

Both scopes, if Public is installed (Administrator PowerShell, signed in as the intended user):

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$env:ProgramFiles\DesktopShortcutCleaner\DesktopShortcutCleaner.ps1" -Action Uninstall -Scope Both

The default is Keep. Append -UninstallMode Restore to restore and remove all cleaner data, or explicitly append -UninstallMode Purge to permanently discard everything in that scope (the command-line flag itself is the user's explicit choice, with no graphical confirmation). Select the scope carefully. To see the same interactive dialogue, use -Action UninstallDialog with one scope. Public operations should use the Public script, not an elevated Personal script. If you opted to keep recovery data after uninstalling, simply redownload and verify the tagged release script when you wish to recover it; the installed script itself will have been removed.

## Tests

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$env:LOCALAPPDATA\DesktopShortcutCleaner\DesktopShortcutCleaner.ps1" -Action SelfTest

If only Public is installed, use the installed Public copy instead. Alternatively, run SelfTest from a freshly downloaded and verified release.

Runs isolated tests in a newly generated temporary folder (retained for inspection): report-only, quarantining a synthetic app shortcut, preserving seven other items and the existing allowlist, restoring a shortcut with an exception, and rejecting a path traversal. Nothing is written into the real Desktop by this test.

For developer regression testing, download and verify the tagged release again if necessary; `Test-Uninstall.ps1` is a separate test harness, not installed with the cleaner. Run it from the extracted release folder using Windows PowerShell. Its v1.0.3 SHA-256 is `C358AEEF13FF0F9F537AEA561543DF75629526AC6460A9B33A16CCA68C006A5B`. Inspect and verify it before unblocking that individual file, just as with the installer. It creates unique synthetic shortcuts, a disabled test-only task and a temporary test registry entry; the task and entry are removed. Fixture folders are retained for inspection. Tests cover Keep, Restore, Purge, conflicting filenames, previously restored archives, unexpected files, reparse-point refusal, task removal/idempotence, registry values and the three dialog controls. No real desktop or installed cleaner data is used.

On Windows 11, both v1.0.2 S4U tasks were installed and manually exercised through Task Scheduler: the synthetic shortcuts disappeared from the real personal and Public Desktops, both quarantine checksums matched exactly, and both tasks completed with result code 0. The task definitions use native SessionUnlock and Logon triggers, S4U logon and the signed Windows PowerShell process, not the v1.0.1 unsigned launcher. The previous launcher had been blocked by a laptop's Windows Code Integrity policy; no security policy was changed to resolve that. The replacement was then installed on the laptop with the original signing policy unchanged; a real workstation unlock ran both tasks successfully at the same time, each returning result code 0.

## Limitations

No way to distinguish manually created versus installer-created app shortcuts with certainty. Existing exceptions are by filename, and anything with the same filename remains protected. Non-executable shortcuts and system launchers are intentionally not moved. The Public Desktop is shared by all interactive users; do not enable Public scope where other users expect new shortcuts to stay. Quarantine and logs are local, and are retained by the default uninstaller choice.

MIT license.
