# Appearance, tabs and input

## Themes and config

**Settings → Appearance** offers a single theme or **Match system appearance** with separate Light and Dark pickers. Each picker opens the searchable theme browser. Switching modes retains your selections. The default pair is TokyoNight Day and TokyoNight Storm. The terminal, tab strip, sidebar and search panel use the resolved background. Settings, Connections and Quick Connect follow its light or dark appearance.

Gastty loads these layers in order, with later assignments taking priority.

1. The bundled defaults.
2. The Settings theme in generated `theme.conf`, for example `theme = light:TokyoNight Day,dark:TokyoNight Storm`.
3. Ghostty’s usual user files, including `~/.config/ghostty/config`, and their includes.
4. Other Settings values in generated `runtime.conf`, including font, cursor, opacity and blur.

If the pickers seem to have no effect, check your user files for a theme or explicit color overrides. Remove the theme line to give control back to Settings. Disabling **Use font ligatures** adds `font-feature = -calt,-liga,-dlig`. Enabling it leaves font features to Ghostty and your font configuration.

**Gastty → Open Ghostty Config…** uses libghostty’s standard editor path selection. This can choose an existing Application Support file ahead of an XDG file and can create an empty file when none exists. **Reload Config** (⇧⌘,) reads changes into open terminals. Keyboard shortcuts for these commands and both input controls can be assigned under **Settings → Keyboard**.

**Opacity** and **Blur** preview changes in visible terminals while you drag. Gastty saves both values together on release or when you quit during a drag. Arrow keys apply each step immediately. The welcome tour keeps a separate draft until you finish.

## Keyboard layouts

Menu shortcuts use the active layout. Press ⌘, for **Settings** and add Shift on the same key for **Reload Config**. On Dvorak – QWERTY ⌘ and Russian layouts, use the QWERTY comma key because holding Command switches the layout. The menu may show the shifted character, such as a semicolon on Swedish or German keyboards or a question mark on French AZERTY. Include Shift when the layout needs it to type a symbol such as the equals sign in **Equalize Splits** (⌃⌘=). [Quick Terminal](COMMAND-PALETTE.md#quick-terminal) follows a physical key.

## Tab position and rows

Choose **Top** or **Sidebar** in **Settings → Appearance**. Use **View → Use Tab Sidebar** (⌥⌘S) to switch live. **Sidebar rows** controls whether the selected pane’s directory or SSH host appears under each title. See [Tab layouts](LAYOUT.md) for compact tabs, narrow windows and the conditional terminal header.

## Tab indicators

Right-click a tab for **Pin Tab** or **Tab Color**. Newly pinned tabs join the end of the pinned group. A thin divider separates pins from regular tabs. The pin symbol, menu checkmark and VoiceOver label identify a pinned tab even when all tabs are pinned. Drag within either group to rearrange it. ⌘1 through ⌘8 select tabs in displayed order, including pins. ⌘9 always selects the last tab. Pinning affects position only. Closing a pinned tab still works normally.

A color tag runs along the bottom of the tab. Increase Contrast adds an outline. Set **Tab color** in the connection editor for a matching sidebar swatch and a default on new tabs. Changing a tab’s color leaves its connection untouched. Colors and pins survive workspace switches and relaunches. Restored local panes start fresh shells. Saved SSH panes wait for [explicit reconnection](SSH.md#disconnect-and-restore).

The diagonal arrows mark a zoomed pane (⇧⌘↩). A lock marks a read-only pane. An orange dot marks a disconnected SSH pane. A blue dot signals a background alert until the tab gets focus. If both apply, the dot is orange and the tooltip and VoiceOver report both conditions. Otherwise the dot shows the last command reported by shell integration in the tab’s selected pane. Green means zero, red means a nonzero exit code, and an unknown status clears the dot. VoiceOver also reports the numeric failure code. Shells and remote sessions that omit command completion events may have no status.

**Show coding agent icons in tabs** recognizes Claude Code, Codex, Gemini CLI, Aider, OpenCode, GitHub Copilot, Cursor Agent and Amp. Gastty checks the PTY’s foreground process on focus and title events, even when the title is locked. It also checks after a shell forks because a title can arrive before the new command takes control of the terminal. Each pane remembers the last process, including a process with no matching icon. One background queue checks the executable name and supported launcher arguments locally, then discards the arguments. Replacing the executable triggers a fresh check. Process exit or command completion clears the icon and triggers one follow-up check for the shell or the next command. There is no recurring scan. Each recognized agent uses an SF Symbol. Its name appears in the tooltip and VoiceOver summary.

A shell with title updates disabled may require refocusing the pane. Wrappers, pipelines, multiplexers and short commands can hide a tool. An SSH client exposes the local client process, so remote agents are generally invisible. Titles trigger a check but never identify an agent. Icons, status and colors are cosmetic and cannot authenticate a host or program.

## Input controls

**Gastty → Secure Keyboard Entry** requests macOS secure event input while the app is active. A shield beside the new-tab button indicates that Gastty holds it. Its tooltip distinguishes manual protection from a password prompt. A focused terminal can also request protection when libghostty detects password entry. The menu shows a dash for automatic protection alone. Moving focus away ends that pane’s request. Manual protection stays selected across app switches. Gastty releases its request when inactive or quitting. Password detection depends on terminal modes and can miss prompts, including remote ones. Use the manual toggle when needed. Set `macos-auto-secure-input = false` in Ghostty config to opt out of automatic requests.

**View → Read-Only Pane** toggles Ghostty’s PTY write lock for the focused pane. A padlock follows the selected pane in each tab. Output, selection and copying remain available. The lock prevents accidental input, including paste. It leaves existing processes and other panes running. Lock state and command status belong to the live shell and reset on relaunch.

## Verification

Run `scripts/smoke-appkit.sh` after a Debug build. The smoke app uses a private home and exercises the PTY with `true`, `false`, a password prompt and two local scripts launched with interpreter flags. It checks that closing the focused prompt releases secure input, that replacing the running script updates the icon, and that an explicit user theme takes priority. To capture just the appearance checks, set `GASTTY_SMOKE_CAPTURE` to an existing absolute output directory. This writes `light.png`, `dark.png`, `light-contrast.png`, `dark-contrast.png` and `settings.png` and exits before the later smoke cases. It drives the app’s appearance and Increase Contrast handlers directly without changing macOS preferences.

### Idle measurements on 17 December 2026

[Three hidden-window Release pairs](benchmarks/2026-12-17-tab-indicators-hidden-recheck.json) compare parent `0234db1` with `a58680e` after the indicator redesign and agent cache changes. With ten shells, median CPU went from 0.045% to 0.032% of one core, interrupt wakeups from 8.1 to 0.8 per second, physical memory from 61.3 to 62.4 MiB and RSS from 80.7 to 80.2 MiB. Both apps ran concurrently on a shared desktop. The sample is too small to establish a performance change. The focused run stopped before the first complete pair.

#### Earlier measurements before the redesign

[Original paired Release samples](benchmarks/2026-12-17-tab-indicators.json) compare parent `0234db1` with the initial implementation and agent icons enabled. Each value is the median of three trials with five seconds to settle and ten seconds of sampling. CPU uses one core as 100%. Each cell shows parent → candidate.

| Live shells in one window | CPU % | Interrupt wakeups/s | Physical MiB | RSS MiB |
|---|---:|---:|---:|---:|
| One, focused | 0.312 → 0.259 | 15.1 → 15.8 | 104.2 → 105.1 | 102.7 → 97.0 |
| Ten, focused | 0.246 → 0.355 | 14.9 → 17.7 | 131.6 → 133.8 | 104.9 → 104.8 |
| Ten, hidden | 0.044 → 0.052 | 0.8 → 0.7 | 62.0 → 63.0 | 98.8 → 100.9 |

The desktop denied synthetic key posting. Both temporary builds opened nine extra tabs via the normal new-tab action on a benchmark-only launch flag. The driver reused the `scripts/bench` process, shell-marker and idle measurement code and checked for ten distinct shells. Launch order alternated between pairs. Seven foreground attempts lost focus and were repeated. Both hidden apps were sampled simultaneously. The focused ten-tab medians rose by 0.109 percentage points of one core, 2.8 wakeups/s and 2.1 MiB. The CPU and wakeup ranges overlap, and three runs on a shared desktop cannot rule out a small regression. A quiet desktop and more pairs would help resolve it.
