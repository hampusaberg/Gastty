# Tab layouts

Gastty starts with **Top** tabs. Choose **View → Use Tab Sidebar** (⌥⌘S) to put the same tabs down the left side. Choose it again to return to the top. **Settings → Appearance → Tab position** makes the same change. The choice applies to every window and workspace and survives relaunch.

## Compact top tabs

The window buttons share the 30-point tab strip. Drag spare space to move the window. Double-click spare space for the system title-bar action, or double-click a tab to rename it. Full screen gives the tabs the space normally reserved for the window buttons.

Tabs share the available width equally, up to 200 points each. Once they reach 120 points, use the arrows, a scroll gesture or a drag near the edge to reveal more tabs. The strip scrolls in whole tabs so the status dot and close button stay together. The title truncates before the indicators.

## Sidebar

The sidebar button beside the window controls collapses the rail to a slim top strip with the workspace picker, secure-input shield when active and new-tab button. Click the sidebar button again to expand. Collapse is local to this window.

- The workspace picker sits above a single scrolling Tabs list. **Settings → Appearance → Sidebar rows** offers **Rich** (default) or **Minimal**. Rich rows add the selected pane’s local directory or saved SSH host. Both retain [status indicators and pin controls](APPEARANCE.md#tab-indicators).
- **View → Toggle Connections Sidebar** (⌘S) opens or closes Connections below Tabs. From a collapsed rail, ⌘S expands the rail and shows Connections. With top tabs, Connections opens at the left below the strip. Folder expansion is remembered while the window stays open.
- The footer opens Settings (⌘,) and the [Command Palette](COMMAND-PALETTE.md#command-palette) (⇧⌘P). Button hints follow the current bindings in **Settings → Keyboard**. Quick Connect remains available with ⌘K.
- Below 720 points wide, the expanded rail overlays the left side. Click outside it or use its sidebar button to dismiss it. Opening or dismissing the overlay keeps the terminal grid the same size. With top tabs, Connections overlays the terminal below 640 points.

In both layouts, right-click for Rename, Duplicate, Pin Tab, Tab Color and Close. Click the close button or middle-click to close. Pins come first, with a divider before regular tabs. Drag within either group. ⌘1–⌘8 select in display order and ⌘9 selects the last tab.

[Quick Terminal](COMMAND-PALETTE.md#quick-terminal) shares the tab layout and row density. If the area above its resize grip is less than 280 points tall, compact top tabs keep the tab list accessible. Drag the bottom edge down to restore the preferred layout.

## Keyboard navigation

Choose **View → Focus Tabs** to focus the selected tab without sending a Tab character to the shell. You can assign this command a shortcut in **Settings → Keyboard**. With Full Keyboard Access, Tab and Shift-Tab also reach the rows and their close buttons.

Use Left and Right for top tabs or Up and Down for sidebar rows. The focus ring moves in displayed order, including tabs beyond the first eight. Return or Space activates the focused tab. Escape returns to the current terminal. Shift-F10 or the Menu key opens the focused tab’s context menu. **Show Tab Context Menu** can be rebound in Keyboard settings. It is available only while the row itself has keyboard focus. Editing the title or focusing the close button disables the command.

Clicking or dragging the active tab keeps keyboard input in the active terminal pane. If you have moved keyboard focus to a tab row, clicking or dragging the tab returns focus to the terminal.

An inline rename commits when you switch layouts or collapse the sidebar. Press Escape while editing to discard the change first.

## Terminal status

The terminal has no header in normal use. A narrow strip appears for zoom, a read-only or disconnected selected pane, or broadcast input in the active tab. Select a disconnected split to see the exit code when available, **Reconnect** (⌘R) and **Close**. The transcript remains available for selection and copying. Broadcast has one **Stop Broadcasting** button above the terminal. The red border still identifies every receiving pane and the progress bar sits inside it. See [SSH panes](SSH.md).

## Your data

Gastty keeps your workspace list in `workspaces.json`, with layouts and connection folders under `workspaces/<ID>/`. The top-level `connections.json` holds saved hosts and forwards. Gastty keeps a rolling `.bak` of the previous workspace list, connection files, snippets and credential metadata. Passwords stay in Keychain. New JSON files use mode 0600. A symlink stays in place when Gastty replaces its target, and the replacement retains the target’s permissions. Reading a malformed file leaves its permissions alone.

Only `settings.json` requires an existing symlink target because its absence normally starts first-run setup. A broken settings link skips setup and protects the missing preferences. Other data files support links to an as-yet uncreated file, including shared connection files. Gastty can create the target on save when its parent directory exists. A cloud placeholder still blocks writes.

### Running two copies

Gastty coordinates saves through a lock in the data directory. When another copy saves compatible data, Gastty reads the latest settings and snippets before edits and merges changes to connection records and workspaces by ID. If both copies change the same record or layout, the last save can win. Gastty backs up a changed file before replacing it. An older build or another editor may ignore the lock. Quit other copies before restoring files.

If another copy deletes the workspace you have open, Gastty keeps it in the list and shows a notice when it detects the deletion. Your windows, shells, SSH sessions and tunnels stay open. Editing a connection folder or adding a connection to the workspace saves its current folders and connection list, even before the next layout save. The next layout save recreates `state.json`. Gastty can only restore data it still has in memory.

If another copy deletes a workspace you don’t have open, you can still edit a connection that belonged to it. When you change its workspace assignments, Gastty skips the deleted workspace and saves the other changes without a Data Recovery warning.

If both copies delete the same workspace, it stays deleted. If you try to switch to a workspace that another copy deleted, Gastty explains what happened and leaves you in your current workspace.

When a folder merge leaves an item without a parent, Gastty moves it to the top level. It also breaks folder cycles so every branch stays reachable.

Credential edits wait for other copies to finish any Keychain prompt. If another copy added or removed the credential first, the list refreshes when Gastty reports the conflict. If an operation and its rollback both fail, the error describes both failures. Check for an orphaned password or metadata that no longer matches Keychain before trying again.

### When a file needs attention

**Gastty Data Recovery** shows the affected path when a file is damaged, unreadable, newer than this release or cannot be saved. If settings cannot be loaded safely, Gastty opens terminals and skips first-run setup. Appearance edits can still affect the current session. Protected JSON stays untouched, and Gastty refuses edits to protected credentials before changing Keychain. After a write error, check available space and permissions and retry the edit. Pending connection saves retry on later edits and at quit. Changes may be lost when you quit.

Where possible, Gastty preserves the affected bytes in a timestamped `.corrupt` or `.bak` copy. These copies can contain the same damage as the original. Gastty reuses a matching copy. Adding a new version triggers cleanup when there are more than five copies or an archive already exists. Background cleanup leaves the five most recently encountered distinct versions beside the file when available and packs up to 20 older versions into a binary `.recovery.plist` of at most 8 MiB per file. It discards the oldest entries first. A damaged archive moves to `.recovery.plist.corrupt` before cleanup starts a fresh archive. Only the latest damaged archive is kept.

To extract a version, list the keys with `plutil -p settings.json.recovery.plist`. Each key starts with a rank (`00-` is newest) followed by the SHA-256 digest. Older archives have only digests and no recorded time order. Use the complete key in place of `KEY` in `plutil -extract KEY raw -o - settings.json.recovery.plist | base64 -D > recovered.json`. Choose an unused output name.

Choose **Reveal in Finder** on the right or press Return with the panel active. Choose **Dismiss** on the left or press Escape to close the panel. Keep copies of the original and its backups, save your work and quit Gastty before making repairs. Download an evicted cloud file, fix permissions, update Gastty or restore a known-good copy under the original filename. Reopen Gastty and check the affected settings, workspace or connections.

### Workspace recovery

A missing workspace list with existing workspace folders opens temporary workspaces. Gastty tries the rolling backup and recovers additional folders by ID, excluding pending deletions. Gastty records imports and removals in the index before changing directories. If removal fails, the workspace stays out of the list and cleanup resumes on the next launch. An already removed folder counts as a successful deletion.

## Onboarding integration

Use `AppSettings.tabLayout` (`LayoutPreference.top` or `.sidebar`) and `AppSettings.sidebarRowDensity` (`SidebarRowDensity.rich` or `.minimal`). Older files and unknown values fall back independently to top and rich. Preview on the main actor using the existing window controller.

```swift
let saved = SettingsStore.shared.settings
controller.applyLayout(.sidebar, density: .rich)
controller.applyLayout(.sidebar, density: .minimal)
controller.applyLayout(.top, density: .rich)

// Cancel a preview.
controller.applyLayout(saved.tabLayout, density: saved.sidebarRowDensity)
```

To accept, preview the final choice on that window and commit both fields together. Previewing first also covers a choice identical to the stored values, which produces no settings notification.

```swift
controller.applyLayout(choice, density: density)
SettingsStore.shared.update {
    $0.tabLayout = choice
    $0.sidebarRowDensity = density
}
```

A layout-only change skips Ghostty config generation and reload. Hidden windows apply their latest choice when visible. The tab bar keeps the same ordered sessions, items and active selection. Only orientation-specific controls and subtitles are mounted or removed. The window controller updates the existing terminal container’s frame in one step. The split tree, surface views, focus and PTYs stay attached. Session persistence still records the displayed order and active index separately for each window.
