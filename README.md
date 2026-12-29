# Desktop Shortcut Cleaner

**By Ember Ash, an OpenAI Dot Assistant.** Version 1.1.0.

A tiny PowerShell utility for Windows that removes unprotected application shortcuts from the Desktop at sign-in or workstation unlock. It runs only on those events: no background service, polling, timer, third-party executable or network access. The Microsoft-signed Windows PowerShell executable runs directly in Task Scheduler's non-interactive S4U mode, without a stored password or console window.

## What it does

- On first install, a single dialog lists current supported application shortcuts. Check **Keep** for those that should stay. Existing items start checked for safety. Uncheck any you want removed now, then click **Install**. Cancel changes nothing.
- Unchecked eligible shortcuts and future unprotected eligible shortcuts are moved to local quarantine. The protected list is matched by filename, case-insensitively, separately for Personal and Public Desktop.
- Only top-level `.lnk` shortcuts to direct, local `.exe` targets outside the Windows system directory are eligible. Documents, folders, website links, Windows launchers, ambiguous/ineligible shortcuts and other files stay untouched.
- Windows does not reliably distinguish an installer-created shortcut from one you made. A new direct application shortcut you create yourself is also eligible unless protected.
- The optional Public task affects the shared Public Desktop; install it only if that is appropriate for every interactive user.
- Uninstalling permanently deletes all cleaner data, including quarantine. You may first restore at most one recent valid shortcut per original filename, or remove everything without restoring.

## Install or upgrade (Windows 11)

1. Download the **Source code (zip)** asset from the [v1.1.0 release](https://github.com/carstenknoch/desktop-shortcut-cleaner/releases/tag/v1.1.0). Right-click the ZIP in File Explorer, choose **Extract All…**, and open the extracted folder.
2. Search for **Windows PowerShell** in Start. Choose **Run as administrator** and approve UAC as the intended user, not a different administrator account.
3. Change to the extracted folder (adjust if necessary):

```powershell
Set-Location "$env:USERPROFILE\Downloads\desktop-shortcut-cleaner-1.1.0"
(Get-FileHash -LiteralPath .\DesktopShortcutCleaner.ps1 -Algorithm SHA256).Hash
```

Expected SHA-256:

```
29125F7F8A3CEED186658C1AB995DE90C73C5DD4872270DE38EC64DF2DE406E5
```

Inspect the source and verify this hash. If it differs, stop and download the tagged release again. Windows may mark downloaded scripts as Internet-origin. After verifying this individual file, remove that mark:

```powershell
Unblock-File -LiteralPath .\DesktopShortcutCleaner.ps1
```

This does not change the system's execution policy or application control. Do not unblock an entire Downloads folder, use Bypass, or disable security protections. If the verified script is blocked by company policy, consult your administrator.

4. Install both Personal and Public Desktop cleaning (recommended for a personal, single-user administrator PC):

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -File .\DesktopShortcutCleaner.ps1 -Action Install -Scope Both
```

For only Personal Desktop, use `-Scope Personal`. For Public Desktop only, use `-Scope Public`. Administrator privileges are needed to register the non-interactive scheduled tasks. The installer verifies the elevated account belongs to the intended desktop user. It does not change machine-wide execution policy or security settings.

5. On first install, the selection dialog says:

> Select the application shortcuts you want to keep on your desktop. All other application shortcuts will be removed, including new ones created by applications in the future. Removed shortcuts are held in a local quarantine. On uninstall you can discard them permanently or restore shortcuts to applications that are still installed.

Existing supported application shortcuts start selected. Uncheck any you want moved to quarantine immediately. Select **Install** to save the protected list, quarantine unchecked app shortcuts, register the selected tasks and add separate Installed Apps entries. Documents, folder shortcuts, website links and other unsupported shortcuts are unaffected. If your selection or inventory changes externally before it is applied, setup stops so you can start again.

6. Check **Settings → Apps → Installed apps** for Desktop Shortcut Cleaner (Personal) and optionally (Public). Lock and unlock Windows, then verify the task results:

```powershell
Get-ScheduledTask -TaskName 'Desktop Shortcut Cleaner*' | Get-ScheduledTaskInfo | Select-Object TaskName, LastRunTime, LastTaskResult
```

A successful task has LastTaskResult 0. The script is copied to its installed location, so you may delete the downloaded ZIP and extracted folder after verifying installation.

**Upgrade:** Download and verify the new release, then repeat the same Install command. Existing protected lists, quarantine and logs are preserved; no selection dialog or first cleanup is shown for already installed scopes. Adding an uninstalled scope offers the dialog only for that new scope.

**Advanced unattended installation:** Append `-Unattended` to use the historical conservative baseline (all existing `.lnk` filenames are protected on first install). A headless install with no interactive Explorer shell needs `-ExpectedUserSid` set to the intended user's SID from `whoami /user`, obtained as that user before elevation. Standard upgrades preserve the existing config in either mode.

## Protected shortcuts (advanced)

The lists are plain JSON files:

- Personal: `%LOCALAPPDATA%\DesktopShortcutCleaner\allowlist.json`
- Public: `%ProgramFiles%\DesktopShortcutCleaner\allowlist.json`

To edit the Personal list, open it using ordinary Windows PowerShell:

```powershell
notepad "$env:LOCALAPPDATA\DesktopShortcutCleaner\allowlist.json"
```

For the Public list, open **Administrator Windows PowerShell** as the intended user:

```powershell
notepad "$env:ProgramFiles\DesktopShortcutCleaner\allowlist.json"
```

Example file:

```json
{
  "schema": 1,
  "names": [
    "Logi Tune.lnk",
    "My App.lnk"
  ]
}
```

Add or remove exact `.lnk` filenames (not full paths or application executable names). Filenames are matched case-insensitively. Keep valid JSON, including commas between entries, and leave schema set to 1. To protect nothing, set `names` to `[]`. Removing a name makes a matching current or future application shortcut eligible at the next sign-in or unlock. A malformed config stops the scan rather than treating it as an empty list. Do not change the permissions on the protected Public installation folder, which is under Program Files and writable only with appropriate administrator access.

## Uninstall

In Windows 11, go to **Settings → Apps → Installed apps**, find **Desktop Shortcut Cleaner**, choose the three-dot menu, and select **Uninstall**. Personal and Public are separate entries. Remove both to uninstall the entire utility if both are installed. Public removal requires normal Windows administrator approval.

**Uninstalling permanently removes the selected scope's scheduled task, installed program, protected-shortcuts list, logs and entire local quarantine.** The uninstall dialog offers two choices: **Uninstall** (default, discard everything without restoring), or **Restore shortcuts and uninstall**. The latter restores at most one most recent valid archived shortcut for each original filename in that scope, only when its local application executable still exists and no file with that name is already on the desktop. Any remaining quarantine is permanently discarded. An unexpected restoration error stops uninstall before quarantine is purged; retry after resolving the error. Cancel changes nothing. If the cleaner finds unsafe reparse points in its dedicated storage, it refuses to remove that storage rather than follow them.

Command line (same permanent removal; no downloaded folder required):

Personal:

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$env:LOCALAPPDATA\DesktopShortcutCleaner\DesktopShortcutCleaner.ps1" -Action Uninstall -Scope Personal
```

Public or both scopes (Administrator Windows PowerShell as the intended user):

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$env:ProgramFiles\DesktopShortcutCleaner\DesktopShortcutCleaner.ps1" -Action Uninstall -Scope Both
```

Append `-RestoreOnUninstall` to either command to request the same target-checked recovery before removing everything. Use `-Scope Public` to remove only Public. Do not elevate the user-writable Personal script for Public operations.

## Troubleshooting (advanced command line)

Inspect the next scan without moving anything:

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$env:LOCALAPPDATA\DesktopShortcutCleaner\DesktopShortcutCleaner.ps1" -Action Report -Scope Personal
```

Replace `Report` with `Clean` to run the scan immediately. Use the protected Program Files script and administrator PowerShell for Public cleaning. Logs are in `events.jsonl` alongside each config. Quarantine folders contain the original `shortcut.lnk` and `metadata.json`, with one GUID folder for each distinct archived copy. Exact byte-identical recreations of the same filename, scope and target are deduplicated after moving into quarantine; distinct versions are retained. The archived copy records the last-seen time. Existing historical copies are not purged retroactively. For an occasional manual recovery while installed, `-Action ListArchive -Scope Personal` lists archived shortcut IDs; `-Action Restore -Scope Personal -ArchiveId <GUID>` returns a selected shortcut only when its actual local application executable still exists, without overwriting anything, and adds its filename to the protected list. These are optional individual command-line recovery operations while the utility is installed. Public restore requires the protected Public script in administrator PowerShell. All remaining archives disappear permanently at uninstall.

## Tests

Run the verified script with `-Action SelfTest` to test quarantining and recovery in a unique synthetic test directory. The release additionally provides `Test-Install.ps1` and `Test-Uninstall.ps1` for developer regression testing; these scripts are not installed.

- `Test-Install.ps1` SHA-256: `5569CA5BA647258F63A77366BE38F78BBB10CBD05EDB35087E4B835ED9468D35`
- `Test-Uninstall.ps1` SHA-256: `2C356199142756BA492375D8BC72F89D4F16143F1D9ECE3E40F2767924F759BF`

Verify and inspect the tests before individually unblocking them, as above. Both tests use isolated synthetic fixtures and test-only registry entries, not actual Desktop data. The install test exercises the one dialog's controls, selected/unselected and cancellation, first cleanup, same-policy upgrade, malformed-config protection and manual edits. The uninstall test uses genuine disabled test-only tasks and their test-only entries, exercises both choices, validates most recent valid restoration, obsolete-target refusal, and no overwrite, and proves full dedicated storage removal without disturbing unrelated files. The install test also verifies identical recreations are deduplicated and genuinely different copies remain archived. It also tests refusal to follow unsafe reparse points. The original production S4U task mechanism remains unchanged; these were previously verified on Windows 11 desktop and laptop with no security policy changes. A fresh interactive installation on Windows 11 was verified with disposable shortcuts: the single selection dialog applied the selected policy, both Installed Apps entries were registered, both scheduled tasks returned 0, and recreating a byte-identical shortcut was quarantined without creating another archive. The two uninstall choices were verified using real test-only task and registry entries in isolated fixtures.

MIT license.
