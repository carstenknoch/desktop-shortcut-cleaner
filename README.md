# Desktop Shortcut Cleaner

A tiny PowerShell utility for Windows: new application shortcuts are moved off the Desktop when you sign in or unlock the workstation. No service, polling, timer or external dependencies. The installer compiles a tiny Windows GUI launcher locally using the built-in Windows PowerShell/.NET Framework compiler; that launcher starts PowerShell with no console window.

**By Ember Ash.** Version 1.0.1.

## What it does

- Uses Windows' actual known-folder locations, including redirected personal Desktops.
- Scans the top level only. Preserves all existing shortcut filenames on first installation.
- Considers only new .lnk files with direct, local .exe targets outside the Windows system directory. It does not run the shortcut or its target.
- Leaves documents, pictures, directories, web shortcuts (.url), folder and document links, Windows launchers, offline files, ambiguous links and explicit symbolic links alone.
- Moves selected shortcuts to a local recoverable quarantine, with metadata and an event log. Nothing is permanently deleted.
- Runs separate Personal (standard user) and optional Public (highest privileges) scheduled tasks at **logon and workstation unlock** only. Neither wakes the PC or polls in the background. The Public task is scoped to Public Desktop and its installed script/configuration are under Program Files.

Windows shortcuts do not reliably identify whether they were created by an installer or by you. Therefore a newly created deliberate application shortcut is also eligible. Use the allowlist to protect it. The cleaner deliberately does not cover every possible shortcut type.

## Install

1. Download DesktopShortcutCleaner.ps1 and inspect it. Open PowerShell in the folder containing it.
2. For your personal Desktop only, run:

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\DesktopShortcutCleaner.ps1 -Action Install -Scope Personal

3. To include Public Desktop, open PowerShell **as administrator while signed in as the intended user**, then run:

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\DesktopShortcutCleaner.ps1 -Action Install -Scope Both

   Alternatively use -Scope Public if the Personal task is already installed.

Use Windows PowerShell (powershell.exe), not PowerShell 7 (pwsh.exe), for Install. To upgrade from 1.0.0, extract the new ZIP and repeat the same Install command for the installed scope. The existing allowlist, quarantine, and event log are retained; only the script, launcher and scheduled task are refreshed.

This applies the execution policy to the individual process, not the machine. No UAC prompts on each run: the optional Public task runs with the registered account's highest privileges. If the account is not an administrator, use Personal only; supplying another account's administrator credentials would register for that account instead.

The install command captures existing shortcut names as exceptions, then registers the tasks. It does not move existing desktop files. Subsequent installs preserve the existing allowlist and quarantine and refresh the task and script. New shortcut names are eligible at the next unlock or logon.

## Review, manually run, exceptions and restoration

From the downloaded script directory, run a no-changes report:

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\DesktopShortcutCleaner.ps1 -Action Report -Scope Personal

To run a scan immediately:

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\DesktopShortcutCleaner.ps1 -Action Clean -Scope Personal

Protect a filename before creating it:

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\DesktopShortcutCleaner.ps1 -Action Allow -Scope Personal -Name "My App.lnk"

Personal storage: %LOCALAPPDATA%\DesktopShortcutCleaner
Public storage: %ProgramFiles%\DesktopShortcutCleaner

Each Quarantine subdirectory is named with a GUID and contains metadata.json and shortcut.lnk. Inspect metadata.json for the original filename. Restore a particular one (replace the GUID):

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\DesktopShortcutCleaner.ps1 -Action Restore -Scope Personal -ArchiveId "00000000-0000-0000-0000-000000000000"

Restore refuses to overwrite an existing name, and adds the restored name to the allowlist automatically. The event log records scans, quarantines and restores. For the Public scope, use Administrator PowerShell and replace Personal with Public.

## Uninstall

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\DesktopShortcutCleaner.ps1 -Action Uninstall -Scope Personal

Use -Scope Public or -Scope Both from Administrator PowerShell to remove the Public task too. Uninstall removes only the named scheduled task and intentionally retains the script, allowlist, logs and quarantine so that recovery remains possible. You can manually remove retained data after reviewing it.

## Tests

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\DesktopShortcutCleaner.ps1 -Action SelfTest

Runs isolated tests in a newly generated temporary folder (retained for inspection): report-only, quarantining a synthetic app shortcut, preserving seven other items and the existing allowlist, restoring a shortcut with an exception, and rejecting a path traversal. Nothing is written into the real Desktop by this test.

On Windows 11, the personal task has also been registered and manually invoked through Task Scheduler: the synthetic shortcut disappeared from the real Desktop, the quarantine checksum matched exactly, and the task completed with result code 0. Task XML confirmed the native SessionUnlock and Logon triggers. Version 1.0.1 was also tested via the actual scheduled task: the locally compiled launcher has PE subsystem 2 (Windows GUI), the task points to it, the test shortcut was archived with matching checksum, and the task returned zero. The windowless unlock was then confirmed on a second Windows 11 laptop. The elevated Public task was installed and exercised on the pilot desktop: a synthetic application shortcut was quarantined with an identical SHA-256 hash, the task returned zero, and all nine existing Public shortcuts remained in place.

## Limitations

No way to distinguish manually created versus installer-created app shortcuts with certainty. Existing exceptions are by filename, and anything with the same filename remains protected. Non-executable shortcuts and system launchers are intentionally not moved. The Public Desktop is shared by all interactive users; do not enable Public scope where other users expect new shortcuts to stay. Quarantine and logs are local and remain until you manually review and clean them up.

MIT license.
