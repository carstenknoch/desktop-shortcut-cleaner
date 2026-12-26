# Desktop Shortcut Cleaner

A tiny PowerShell utility for Windows: new application shortcuts are moved off the Desktop when you sign in or unlock the workstation. No service, polling, timer or external dependencies. The tasks run the Microsoft-signed Windows PowerShell executable directly in Task Scheduler's native non-interactive S4U mode, with no stored password, no custom launcher executable and no console window. Local files only; S4U cannot access network shares or EFS-encrypted files. The Windows signing and application-control policies remain active.

**By Ember Ash.** Version 1.0.2.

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

The install command captures existing shortcut names as exceptions, then registers the two native event triggers. Subsequent installs preserve the existing allowlist, logs and quarantine, replace the script and refresh the same tasks in place. Version 1.0.2 replaces the v1.0.1 custom launcher with the native Windows PowerShell action; any previous unused launcher is not invoked. No new executable is built or distributed.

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

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\DesktopShortcutCleaner.ps1 -Action Uninstall -Scope Personal

Use -Scope Public or -Scope Both from Administrator PowerShell to remove the Public task too. Uninstall removes only the named scheduled task and intentionally retains the script, allowlist, logs and quarantine so that recovery remains possible. You can manually remove retained data after reviewing it.

## Tests

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\DesktopShortcutCleaner.ps1 -Action SelfTest

Runs isolated tests in a newly generated temporary folder (retained for inspection): report-only, quarantining a synthetic app shortcut, preserving seven other items and the existing allowlist, restoring a shortcut with an exception, and rejecting a path traversal. Nothing is written into the real Desktop by this test.

On Windows 11, both v1.0.2 S4U tasks were installed and manually exercised through Task Scheduler: the synthetic shortcuts disappeared from the real personal and Public Desktops, both quarantine checksums matched exactly, and both tasks completed with result code 0. The task definitions use native SessionUnlock and Logon triggers, S4U logon and the signed Windows PowerShell process, not the v1.0.1 unsigned launcher. The previous launcher had been blocked by a laptop's Windows Code Integrity policy; no security policy was changed to resolve that. The replacement was then installed on the laptop with the original signing policy unchanged; a real workstation unlock ran both tasks successfully at the same time, each returning result code 0.

## Limitations

No way to distinguish manually created versus installer-created app shortcuts with certainty. Existing exceptions are by filename, and anything with the same filename remains protected. Non-executable shortcuts and system launchers are intentionally not moved. The Public Desktop is shared by all interactive users; do not enable Public scope where other users expect new shortcuts to stay. Quarantine and logs are local and remain until you manually review and clean them up.

MIT license.
