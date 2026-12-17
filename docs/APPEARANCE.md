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

## Tab indicators

Right-click a tab for **Pin Tab** or **Tab Color**. Newly pinned tabs join the right edge of the pinned group. Drag within either group to rearrange it. ⌘1 through ⌘8 select tabs in displayed order, including pins. ⌘9 always selects the last tab. Pinning affects position only. Closing a pinned tab still works normally.

The vertical color mark is independent of the exit dot. Set **Tab color** in the connection editor for a matching sidebar swatch and a default on new tabs. Changing a tab’s color leaves its connection untouched. Colors and pins survive workspace switches and relaunches. Restored tabs start fresh local shells as usual.

The dot shows the last command reported by shell integration in the tab’s selected pane. Green means zero, red means a nonzero exit code, and an unknown status clears the dot. VoiceOver also reports the numeric failure code. Shells and remote sessions that omit command completion events may have no status.

**Show coding agent icons in tabs** recognizes Claude Code, Codex, Gemini CLI, Aider, OpenCode, GitHub Copilot, Cursor Agent and Amp. Gastty asks libghostty for the PTY’s foreground process group leader on focus and after coalesced title events. A title can arrive before the shell launches the command, so detection shares the title update delay. Process name and supported launcher arguments are checked locally off the main thread. The arguments are discarded. A process exit event or shell completion clears the icon. There is no recurring scan. Installed app icons come from macOS, with SF Symbols as fallbacks.

A shell with title updates disabled may require refocusing the pane. Wrappers, pipelines, multiplexers and short commands can hide a tool. An SSH client exposes the local client process, so remote agents are generally invisible. Titles trigger a check but never identify an agent. Icons, status and colors are cosmetic and cannot authenticate a host or program.

## Input controls

**Gastty → Secure Keyboard Entry** requests macOS secure event input while the app is active. A shield on the focused tab indicates that Gastty holds it. A focused terminal can also request protection when libghostty detects password entry. The menu shows a dash for automatic protection alone. Moving focus away ends that pane’s request. Manual protection stays selected across app switches. Gastty releases its request when inactive or quitting. Password detection depends on terminal modes and can miss prompts, including remote ones. Use the manual toggle when needed. Set `macos-auto-secure-input = false` in Ghostty config to opt out of automatic requests.

**View → Read-Only Pane** toggles Ghostty’s PTY write lock for the focused pane. A padlock follows the selected pane in each tab. Output, selection and copying remain available. The lock prevents accidental input, including paste. It leaves existing processes and other panes running. Lock state and command status belong to the live shell and reset on relaunch.

## Verification

Run `scripts/smoke-appkit.sh` after a Debug build. The smoke app uses a private home, exercises the PTY with `true`, `false`, a temporary echo change and a local stub named `codex`, and verifies an explicit user theme takes priority. To capture just the appearance checks, set `GASTTY_SMOKE_CAPTURE` to an existing absolute output directory. This writes `light.png`, `dark.png` and `settings.png` and exits before the later smoke cases. It drives the appearance handler directly without changing macOS preferences.

### Idle measurements on 17 December 2026

[Paired Release samples](benchmarks/2026-12-17-tab-indicators.json) compare parent `0234db1` with these changes and agent icons enabled. Each value is the median of three trials with five seconds to settle and ten seconds of sampling. CPU uses one core as 100%. Each cell shows parent → candidate.

| Live shells in one window | CPU % | Interrupt wakeups/s | Physical MiB | RSS MiB |
|---|---:|---:|---:|---:|
| One, focused | 0.312 → 0.259 | 15.1 → 15.8 | 104.2 → 105.1 | 102.7 → 97.0 |
| Ten, focused | 0.246 → 0.355 | 14.9 → 17.7 | 131.6 → 133.8 | 104.9 → 104.8 |
| Ten, hidden | 0.044 → 0.052 | 0.8 → 0.7 | 62.0 → 63.0 | 98.8 → 100.9 |

The desktop denied synthetic key posting. Both temporary builds opened nine extra tabs via the normal new-tab action on a benchmark-only launch flag. The driver reused the `scripts/bench` process, shell-marker and idle measurement code and checked for ten distinct shells. Launch order alternated between pairs. Seven foreground attempts lost focus and were repeated. Both hidden apps were sampled simultaneously. The focused ten-tab medians rose by 0.109 percentage points of one core, 2.8 wakeups/s and 2.1 MiB. The CPU and wakeup ranges overlap, and three runs on a shared desktop cannot rule out a small regression. A quiet desktop and more pairs would help resolve it.
