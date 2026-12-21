# Welcome tour

On first launch, Gastty shows an eight-step tour before opening or restoring your terminals. Use **Help → Show Welcome Tour…** to revisit it. Choosing the menu again brings the same tour forward. Reopening skips the first-launch update check and leaves your windows and shells running.

Release builds check the update feed in the background after showing the tour. If a newer version is available, an **Update** button appears at the top. You can keep going or skip the tour while offline. After the tour closes, the usual Sparkle update checks take over. If macOS App Shortcuts remaps a Gastty command, the first terminal shows the conflict.

## Background notifications

Choose **Settings → Notifications → Enable Notifications…** to let macOS show alerts from background terminals and report commands that finish after at least five seconds while you’re away from the pane. Command completion requires shell integration. After allowing or declining, choose **Manage in System Settings…** to change the decision. Background tab indicators work even with notifications off.

## Try a layout

Choose **Top tabs** for a compact strip or **Sidebar** for a vertical list. Select **Rich** to see a folder or saved SSH host under each title, or **Minimal** to fit more rows. Gastty starts with Top tabs and remembers Rich as the default sidebar style.

The two illustrations work with no terminal open. With a terminal open, move the tour aside and try each option. The frontmost visible regular terminal previews the choice. Quick Terminal previews it when no regular terminal is visible. Until you pick a layout or row style, the controls follow changes made in Settings or the View menu. **Back** keeps the draft. Finishing applies the layout and row style together to every window. **Skip**, Escape and the close button discard the draft and restore the saved layout. Each exit completes first launch.

To switch later, use **View → Use Tab Sidebar** (⌥⌘S) or **Settings → Appearance**, where you can also change the row style. See [Tab layouts](LAYOUT.md) for narrow windows and Quick Terminal.

## Choose a look

Pick a theme tile or open **Browse all themes…** to search. With **Match system appearance** on, the tour edits only the light or dark theme indicated on the appearance page. A theme in your [Ghostty config](APPEARANCE.md#themes-and-config) takes priority.

The sample shows the selected theme over whatever is behind the tour. Drag the opacity and blur sliders or choose **Try translucent** for 85% opacity and a blur radius of 20. First launch starts at 100% opacity with blur off. Reduce Transparency and Increase Contrast keep the background opaque.

When you reopen the tour, the sliders start at your saved values. Open terminals also preview opacity and blur. Leaving this page restores their saved backgrounds and keeps your choices in the tour until you finish or dismiss it.

## Day to day

The examples are illustrations. They run once per visit and show their final state immediately with Reduce Motion. They never start a connection, upload a file or access a security key.

| Page | Try it in a terminal |
| --- | --- |
| SSH from one place | Open Connections (⌘S) or Quick Connect (⌘K). Save jump hosts and port forwards. Option-drag to upload to a saved pane. Copy a disconnected transcript before Reconnect (⌘R). See [SSH panes and security keys](SSH.md). |
| Work across panes | Search with [Command Palette](COMMAND-PALETTE.md) (⇧⌘P) or toggle [Quick Terminal](COMMAND-PALETTE.md#quick-terminal) (Control + backtick on US keyboards, Control + < on many European ISO keyboards). Split Right (⌘D) and Zoom Focused Pane (⇧⌘Return). Snippets (⇧⌘S) insert into one pane. Broadcast (⇧⌘B) sends typing to all writable panes in the tab. |
| Keep track of running jobs | Right-click to pin or color tabs. Check exit dots, agent icons, background alerts and OSC 9;4 progress. Use **Gastty → Secure Keyboard Entry** or **View → Read-Only Pane**. See [Tab indicators and input](APPEARANCE.md#tab-indicators). |

These are default shortcuts. The tour reads your bindings from **Settings → Keyboard** and omits the keys for unbound commands.

## Navigate and finish

Use Back and Continue or the left and right arrows to move between pages. Return advances. On the final page, Right Arrow leaves the summary open. Use Return, Space or the confirmation button to save. Focused controls use their normal keys. With Keyboard Navigation enabled, Tab and Shift-Tab move between controls and Space selects a button. Escape dismisses the theme browser first if it is open.

Review the shortcuts page and the final summary. Choose **Start Using Gastty** on first launch or **Done** on later visits to save. On first launch, skipping also opens the initial terminal. The existing `hasCompletedOnboarding` setting controls automatic presentation, so upgrading a completed installation does not restart the tour.
