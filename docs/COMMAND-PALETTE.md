# Command Palette and Quick Terminal

## Command Palette

Press ⇧⌘P in a terminal window, click **Palette** in the [tab sidebar](LAYOUT.md#sidebar) footer, or choose **View → Command Palette**. Type part of a name. Matches at the start of a title or at word boundaries rank higher, so `nt` finds **New Tab**. Underlines show the matching characters. Clear the query to see recent selections first. Gastty remembers the last 20 distinct selections until quit.

| Start with | Search | Example |
| --- | --- | --- |
| `>` | Available menu commands | `> split` |
| `@` | Saved SSH connections in this workspace, including usernames and hosts | `@ staging` |
| `#` | Open tabs and windows, including Quick Terminal | `# logs` |
| No prefix | All of the above, plus available snippets and other workspaces | `deploy` |

Move with ↑ and ↓ or ⌃P and ⌃N. Press Return or click a row to choose it. Esc cancels and returns to the pane. Clicking outside dismisses the palette. If you open Quick Connect with ⌘K while the palette is open, the connection opens in the palette’s original terminal window. The search field keeps query text out of the terminal.

Choose **Use Tab Sidebar** to switch between top tabs and sidebar rows. **Focus Tabs** moves keyboard focus to the selected tab. Use the arrow keys to browse, Shift-F10 for the row menu or Esc to return to the pane. Change row density in **Settings → Appearance → Sidebar rows**.

Gastty checks menu availability again after restoring pane focus. **Change Theme** opens the Settings theme browser. When matching system appearance it edits the light or dark theme for the current macOS appearance. **Split Right** and **Split Down** keep ⌘D and ⇧⌘D. Remap them and the palette under **Settings → Keyboard**.

**Snippet · Insert** sends a single line to the original pane without Return. **Snippet · Review** opens the [Snippets picker](SSH.md#snippets) for placeholders and snippets marked **Run immediately**. Check the command and destination before sending. Read-only panes, disconnected sessions and detected password prompts omit snippets. Password detection can miss prompts, especially on remote systems.

## Quick Terminal

With Gastty running, press **Control + backtick** from any app. On a US keyboard, backtick is the key left of **1**. On many European ISO keyboards, including Swedish, use **Control + <** with the key next to left Shift. **Settings → Keyboard → Quick Terminal** shows the symbol for your current layout. The shortcut stays on the same physical key when you switch layouts.

When you switch input sources, Gastty checks the global shortcut against menu commands, including fixed shortcuts such as ⌘Q. If the keys collide, Gastty suspends the global shortcut and names the conflicting command in **Settings → Keyboard → Quick Terminal**. Switch back to restore the shortcut or record a different one.

You can also choose **View → Toggle Quick Terminal**. The panel opens under the pointer’s display menu bar, joins Spaces and supports tabs, splits, Find and the command palette. It follows the [tab layout](LAYOUT.md) preference, temporarily using compact top tabs when less than 280 points remain above the resize grip.

Quick Terminal uses AppKit’s nonactivating panel style for the initial slide. It positions the panel on the current Space and focuses the terminal before activating Gastty. This order helps keep regular windows in place. macOS may still switch Spaces when activating Gastty over a full-screen app.

Once Gastty is active, the usual menu shortcuts, remaps, command palette and [broadcast paste confirmation](SSH.md#broadcast) work through the focused pane. If you press a Command shortcut during activation, Gastty checks that the same pane still has focus before asking the menu to handle it. If the menu is unavailable you may hear a beep. Wait for the slide to finish and try again. Secure Keyboard Entry also follows the panel during the handoff.

A second press hides the panel and keeps the shells running. If you opened Quick Terminal from another app and stayed in the panel, Gastty asks macOS to return focus to that app. Choosing a different window takes precedence. Closing the final pane or typing `exit` in the last shell ends that panel. The next toggle starts fresh.

In **Settings → Keyboard → Quick Terminal** you can

- Disable the global shortcut while keeping the menu command.
- Click the recorder and press a combination with Control, Option or Command. Esc cancels and Delete clears it. The global shortcut follows the recorded physical key. If macOS refuses registration, a notice appears here. Choose another combination or free the shortcut and switch it off and on again.
- Turn off **Hide when focus moves away**, enabled by default.
- Set **Height** from 15% to 100% of the usable display height. The default is 40%.
- Set **Width** from 30% to 100% of the usable display width. The default is 60%. The panel stays centred and uses at least 900 points, or the full usable width on a narrower display.

Drag either side to resize around the centre or drag the bottom edge to adjust height. On macOS 15 or later, drag a bottom corner to change both. Releasing the mouse saves the new percentages. The panel stays on its display during resizing and Settings changes. Each new reveal uses the display under the pointer.

The hotkey requests exclusive Carbon registration without Accessibility or Input Monitoring permission. Holding the shortcut suppresses repeats. If macOS misses a key release, pause briefly before trying again. The slide lasts about 170 ms. Reduce Motion makes the transition immediate.

Quick Terminal stays live across workspace changes and keeps Gastty running when the last regular window closes. Its tabs and splits are excluded from workspace and relaunch snapshots. Switching workspaces with only Quick Terminal open preserves the layout saved when the last regular window closed. Quitting checks for running processes in the panel even while hidden. The shortcut, visibility preferences and size survive relaunch.

### Hidden surfaces

At the end of a hide, `QuickTerminalPanel` calls `orderOut` and immediately asks the terminal controller to sync presentation. `SurfaceHostView` treats an ordered-out window as invisible even if AppKit’s occlusion notification is late. The transition calls `ghostty_surface_set_occlusion(surface, false)` and clears focus. The Boolean means visible. Detached background tabs already follow this path. A later visibility notification is deduplicated. The PTY and its processes remain live, so a busy shell can still use CPU.
