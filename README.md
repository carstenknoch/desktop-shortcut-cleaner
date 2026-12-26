# Desktop Shortcut Cleaner

A tiny PowerShell utility for Windows: new application shortcuts are moved off the Desktop when you sign in or unlock the workstation. No service, polling, timer or external dependencies. The tasks run the Microsoft-signed Windows PowerShell executable directly in Task Scheduler's native non-interactive S4U mode, with no stored password, no custom launcher executable and no console window. Local files only; S4U cannot access network shares or EFS-encrypted files. The Windows signing and application-control policies remain active.

**By Ember Ash.** Version 1.0.3.

## What it does

- Uses Windows' actual known-folder locations, including redirected personal Desktops.
- Scans the top level only. Preserves all existing shortcut filenames on first installation.
- Considers only new .lnk files with direct, local .exe targets outside the Windows system directory. It does not run the shortcut or its target.
- Leaves documents, pictures, directories, web shortcuts (.url), folder and document links, Windows launchers, offline files, ambiguous links and explicit symbolic links alone.
- Moves selected shortcuts to a local recoverable quarantine, with metadata and an event log. Nothing is permanently deleted.
- Runs separate Personal (standard privilege) and optional Public (highest privileges) scheduled tasks at **logon and workstation unlock** only. Neither wakes the PC or polls in the background. The Public task is scoped to Public Desktop and its installed script/configuration are under Program Files.

Windows shortcuts do not reliably identify whether they were created by an installer or by you. Therefore a newly created deliberate application shortcut is also eligible. Use the allowlist to protect it. The cleaner deliberately does not cover every possible shortcut type.

## Install or upgrade

1. Download and inspect DesktopShortcutCleaner.ps1. Open Windows PowerShell **as administrator while signed in as the intended user**, then navigate to the folder containing the script.
2. For only the personal Desktop:

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\DesktopShortcutCleaner.ps1 -Action Install -Scope Personal

3. For the personal Desktop and Public Desktop:

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\DesktopShortcutCleaner.ps1 -Action Install -Scope Both

Use -Scope Public if only the Public task needs upgrading. Administrator access is required to register passwordless non-interactive tasks, even for the least-privilege Personal task. Do not sign in with a different administrator account, which would register the tasks for that account instead.

The install command captures existing shortcut names as exceptions, then registers the two native event triggers. Subsequent installs preserve the existing allowlist, logs and quarantine, replace the script and refresh the same tasks in place. Version 1.0.2 replaces the v1.0.1 custom launcher with the native Windows PowerShell action; any previous unused launcher is not invoked. No new executable is built or distributed. Version 1.0.3 also registers each installed scope in Windows Settings. Rerun Install to upgrade without changing the existing allowlist or quarantine.

The scheduled action requests RemoteSigned for that one PowerShell process. If your system's application-control or PowerShell policy blocks this script, stop and consult the administrator rather than bypass the protection. The installer does not change any signing, antivirus, application-control or machine-level execution policy.

## Review, manually run, exceptions and restoration

From the downloaded script directory, run a no-changes report:

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\DesktopShortcutCleaner.ps1 -Action Report -Scope Personal

To run a scan immediately:

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\DesktopShortcutCleaner.ps1 -Action Clean -Scope Personal

Protect a filename before creating it:

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\DesktopShortcutCleaner.ps1 -Action Allow -Scope Personal -Name "My App.lnk"

Personal storage: %LOCALAPPDATA%\DesktopShortcutCleaner
Public storage: %ProgramFiles%\DesktopShortcutCleaner

Each Quarantine subdirectory is named with a GUID and contains metadata.json and shortcut.lnk. Inspect metadata.json for the original filename. Restore a particular one (replace the GUID):

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\DesktopShortcutCleaner.ps1 -Action Restore -Scope Personal -ArchiveId "00000000-0000-0000-0000-000000000000"

Restore refuses to overwrite an existing name, and adds the restored name to the allowlist automatically. The event log records scans, quarantines and restores. For the Public scope, use Administrator PowerShell and replace Personal with Public.

## Uninstall

In Windows 11, open **Settings → Apps → Installed apps** and search for **Desktop Shortcut Cleaner**. Personal and Public are separate entries because they belong to different Windows security scopes. Select the three-dot menu on the relevant entry and choose **Uninstall**. If both scopes are installed, uninstall both entries to remove the entire utility. Public removal requires administrator approval.

The removal dialog offers three choices:

1. **Keep recovery data (default):** remove the task, Installed Apps entry and program files; retain the allowlist, event log and quarantined shortcuts.
2. **Restore and remove:** return all recoverable shortcuts to their current scope's Desktop, then remove all cleaner data. Existing filenames are never overwritten. A conflicting name or other restore failure stops data deletion; the task is removed, and the remaining files and uninstall entry are retained so you can retry.
3. **Permanently discard:** remove the task, entry and entire dedicated cleaner folder, including quarantine, with an additional irreversible-deletion confirmation. No restored shortcuts are created.

Cancel closes the dialog without changing anything. Storage containing unexpected reparse points is not recursively removed. Keep-mode recovery is possible using the downloaded release script's Restore command on an archived GUID, or by reinstalling; existing recovery data is preserved on upgrade.

For command-line removal from the downloaded release folder:

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\DesktopShortcutCleaner.ps1 -Action Uninstall -Scope Personal

The default is Keep. Specify -UninstallMode Restore to restore and remove all cleaner data, or explicitly specify -UninstallMode Purge to permanently discard everything in that scope (the command-line flag itself is the user's explicit choice, with no graphical confirmation). Use -Scope Public or -Scope Both from Administrator PowerShell as the intended user. Select the scope carefully. To see the same interactive dialogue, use -Action UninstallDialog with one scope.

## Tests

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\DesktopShortcutCleaner.ps1 -Action SelfTest

Runs isolated tests in a newly generated temporary folder (retained for inspection): report-only, quarantining a synthetic app shortcut, preserving seven other items and the existing allowlist, restoring a shortcut with an exception, and rejecting a path traversal. Nothing is written into the real Desktop by this test.

Run `Test-Uninstall.ps1` using Windows PowerShell from the release folder for isolated uninstall regression tests. It creates unique synthetic shortcuts, a disabled test-only task and a temporary test registry entry; the task and entry are removed. Fixture folders are retained for inspection. Tests cover Keep, Restore, Purge, conflicting filenames, previously restored archives, unexpected files, reparse-point refusal, task removal/idempotence, registry values and the three dialog controls. No real desktop or installed cleaner data is used.

On Windows 11, both v1.0.2 S4U tasks were installed and manually exercised through Task Scheduler: the synthetic shortcuts disappeared from the real personal and Public Desktops, both quarantine checksums matched exactly, and both tasks completed with result code 0. The task definitions use native SessionUnlock and Logon triggers, S4U logon and the signed Windows PowerShell process, not the v1.0.1 unsigned launcher. The previous launcher had been blocked by a laptop's Windows Code Integrity policy; no security policy was changed to resolve that. The replacement was then installed on the laptop with the original signing policy unchanged; a real workstation unlock ran both tasks successfully at the same time, each returning result code 0.

## Limitations

No way to distinguish manually created versus installer-created app shortcuts with certainty. Existing exceptions are by filename, and anything with the same filename remains protected. Non-executable shortcuts and system launchers are intentionally not moved. The Public Desktop is shared by all interactive users; do not enable Public scope where other users expect new shortcuts to stay. Quarantine and logs are local, and are retained by the default uninstaller choice.

MIT license.
