# Codex Migrate for Windows

Back up local Codex chats, move to a different Windows profile and recover the sidebar after signing in. A separate option copies project folders so the restored projects can find their files.

Independent, unofficial utility. Tested with Windows PowerShell 5.1 and Windows SQLite on Windows 11. It uses observed local database formats that can change. Keep the original drive until you have opened your important chats and projects on the new PC.

## Quick start

1. Download **Codex-Migrate-Windows.zip** from [Releases](https://github.com/Avaxerrr/codex-migrate/releases/latest). The download contains only the tool. Keep it separate from your personal backup.
2. Review the source. If Windows marks the trusted download as blocked, open the ZIP properties and select **Unblock** before extracting. Extract the entire ZIP to a short local path. Keep the `src` folder next to `Start.cmd`.
3. Quit ChatGPT and Codex completely, including tray icons, CLI sessions and editor integrations. Save work and close programs that write to project folders.
4. Double-click **Start.cmd**. Run it as your normal Windows user. No installation, Python, API key, account password or administrator rights are needed by the script.

### Before replacing a drive

- Choose **1**. Press Enter for this PC, or type `OLD` to select the original user's `.codex` folder on a mounted Windows drive. Old-drive mode assumes Windows originally used the same system drive letter as the current PC.
- Type `FULL` if you want private configuration and worktree files saved in a separate **Review** archive. Press Enter to omit these.
- Type `FILES` to include eligible project folders. This is a separate choice from FULL. Check every listed path. Hidden files, Git history, ignored files and secrets such as `.env` can be included.
- Select a private backup location on another disk. Confirm with `COPY`. Wait for **Backup ready**. Read `Inventory.txt` for warnings and exclusions. Use **2** to verify the copy on the destination drive.
- Keep the **whole** `Saved-Chats-...` folder together. A successful backup contains `verified.json` and `data`, plus any selected extras. The .cmd file alone cannot recover your data.

### On the new PC

Run **Start.cmd** for each step. Select the same `verified.json` whenever prompted.

| Menu | Action |
| --- | --- |
| **3** | Type `RESTORE`. The tool stages the profile and updates known working paths. It preserves the existing profile as `Codex-previous-...`. The two histories stay separate. |
| **4** | If you selected FILES, restore missing project directories. Existing directories are skipped in full, even if empty. Reconcile those manually from the backup. |
| **6** | If needed, add the saved personal `.agents\skills` folder. An existing skills folder is preserved. |
| **8** | Optionally restore trusted worktree files after restoring main repositories. Check the Git notes below. |

Open Codex and sign in with the original account and workspace. Check a pinned chat, an older conversation, sections, project folders, attachments and any uncommitted changes.

**Sections empty after sign-in?** Let the sidebar finish loading. Quit the app and the tray icon, run **5** and type `PROJECTS`. This reapplies saved project definitions, assignments, custom sections, order and pins. It requires overlapping thread IDs. It saves the previous selected settings locally. Reopen Codex.

**Project name dimmed?** Check the folder in Edit project. A chat backup may contain its path without the underlying source files. Restore the actual repository or point the project to the correct location.

## Recovery

- **Locked folder**. Windows gets 15 seconds to release the folder. If activation fails and the original location is free, the tool attempts to put the previous profile back. Keep all folders. Restart Windows, leave Codex closed, then check the paths in the message. A new restore creates a fresh staging copy and needs additional disk space.
- **Switch back**. Close the app and choose **7**. Select the `Codex-previous-...` folder created by this tool. Type `UNDO`. The displaced profile is also preserved. This switches Codex home only. It does not undo external project or personal skill copies.
- **Verification failed**. Stop. Keep the original disk and obtain another intact copy. A missing `verified.json` means the folder is incomplete or the wrong folder was selected.
- **Older backups**. Version 5 `Saved-Chats` manifests from the earlier Windows helper are supported. They have no external project archive. Version 6 adds the optional project payload.

## What moves

| Category | Handling |
| --- | --- |
| Local chat history | Sessions, archived and compressed transcripts, indexes, supported state, thread history, turn metadata, goals, attachments, generated images, visualizations and turn snapshots. State snapshots omit remote-control enrollments. |
| Sidebar | Selected SQLite settings, or legacy JSON when the sidebar database is absent. Some settings are account-specific. |
| Personalization | Local memories, instructions, prompts, custom agents, pets and user skills. Inspect them before use. Cloud content depends on the signed-in account. |
| FULL | Configuration, hooks, rules, environments, custom plugins, default worktrees, local automation files and supported schedule fields go to `Review`. Configuration and tasks remain inactive. Review and adapt selected files manually. |
| FILES | Regular files in detected local project roots under the source profile. Overlapping roots are consolidated. Check the inventory for missing paths, junctions, cloud placeholders, unsupported roots and skipped links. Copy any external drives, custom worktrees and unregistered projects separately. |
| Exclusions | Top-level Codex sign-in files, browser data, downloaded plugin caches, system skills, sandbox state, unknown app files and logs. This is a selective migration, not a disk image. |

The tool supports standard drive-letter Windows profiles under `Users`. It remaps known paths in thread state, project roots and selected sidebar settings. It leaves historical messages, compressed session contents, arbitrary configuration strings and paths outside the original profile unchanged. A custom Codex home or separate database home requires manual migration. Deep directory trees can encounter Windows path limits. Use short backup paths.

### Git worktrees

The Review archive includes default worktree files when FULL is selected. A worktree needs the main repository including its hidden `.git` metadata. Option 8 only restores the worktree files to an absent `.codex\worktrees` directory. It preserves the original Git pointer files. If paths changed, inspect them and use [git worktree repair](https://git-scm.com/docs/git-worktree) from the trusted main repository with the relocated worktree paths. Confirm `git worktree list` and `git status`. Check ignored files, submodules and local changes before discarding originals.

## Privacy and integrity

There is no upload, sync, telemetry or encryption feature. Use a private encrypted drive. Only restore backups you created and trust. Source projects, instructions, skills, transcripts, attachments and archived configuration can contain credentials or executable code. Never post a backup, manifest, inventory, database, log or personal path in a public issue.

SHA-256 checks file integrity against the local manifest. It cannot authenticate the author or prove that every application feature is supported. Do not edit the manifest. A database check can create SQLite sidecar files. Profiles and backups need writable local storage.

## Command line and tests

Use Windows PowerShell 5.1. Interactive confirmations still apply.

```powershell
.\Migrate.ps1 -Action Backup -Bundle 'E:\Private\Saved-Chats-New' -Full -IncludeProjects
.\Migrate.ps1 -Action Verify -Bundle 'E:\Private\Saved-Chats-New'
.\Migrate.ps1 -Action Restore -Bundle 'E:\Private\Saved-Chats-New'
.\Migrate.ps1 -Action Sidebar -Bundle 'E:\Private\Saved-Chats-New'
```

From a source checkout, run `powershell.exe -NoProfile -File .\tests\Smoke.ps1`. It uses synthetic records on a temporary substituted drive and replaces the process check and confirmation prompts in the test process. It exercises file verification, corrupt input, profile changes, sidebar repair, project files, personal skills, worktrees, a real file lock and rollback. The release ZIP omits development tests.
