# Gastty

[![CI](https://github.com/hampusaberg/Gastty/actions/workflows/ci.yml/badge.svg)](https://github.com/hampusaberg/Gastty/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/hampusaberg/Gastty?sort=semver)](https://github.com/hampusaberg/Gastty/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

A fast, GPU-accelerated macOS terminal built on [libghostty](https://github.com/ghostty-org/ghostty) with a native Swift/AppKit shell. Tabs, splits, a saved-connections sidebar with folders, SSH jumphost support, theme-aware chrome — all the daily-driver pieces, none of the Electron weight.

**Download (Apple Silicon only):** grab the latest DMG from [Releases](https://github.com/hampusaberg/Gastty/releases). Or build from source — see below.

## Run (Debug build)

After [building](#build), launch the debug `.app` directly:

```sh
open build/Build/Products/Debug/Gastty.app
```

Or double-click `build/Build/Products/Debug/Gastty.app` in Finder. Debug and local Release builds use ad hoc signing and `TerminalLocal.entitlements` so they can load Sparkle without a Developer ID. Only the local variant disables library validation.

For rapid iteration: open `Gastty.xcodeproj` in Xcode and hit `⌘R`. Xcode rebuilds and launches automatically.

## Build

Requires: an Apple Silicon Mac, macOS 13+, Homebrew, Xcode 15+. Gastty does not support Intel Macs.

```sh
brew install xcodegen
git clone --recursive git@github.com:hampusaberg/Gastty.git
cd Gastty
zig_dir=$(./scripts/install-zig.sh)   # Verify Zig 0.17.0 in a private directory
PATH="$zig_dir:$PATH" ./scripts/build-libghostty.sh
xcodegen                            # generates Gastty.xcodeproj
xcodebuild -project Gastty.xcodeproj -scheme Gastty -configuration Debug \
           -derivedDataPath build/ -destination 'platform=macOS' build
open build/Build/Products/Debug/Gastty.app
```

The build script:
1. Builds `libghostty` as an xcframework via Ghostty's own `zig build`
2. Copies it to `Frameworks/GhosttyKit.xcframework/`
3. Copies the terminfo file, shell-integration scripts, and themes into `Resources/`
4. Routes the bundled shell scripts’ SSH functions through Gastty’s launcher. Re-run the build script after updating Ghostty or the integration adapter.

## Status

Daily-driver feature-complete. The small / medium polish items from the original plan have all shipped — what's left is the bigger-features bucket in the [Roadmap](#roadmap) below.

### Terminal & layout

**Compact top tabs** share one row with the window buttons by default. Choose **View → Use Tab Sidebar** (⌥⌘S) to switch live. The sidebar offers rich or minimal rows, a workspace picker and a Connections section (⌘S). Narrow windows use an overlay. See [Tab layouts](docs/LAYOUT.md).

| Feature | Status |
|---|---|
| [Command Palette](docs/COMMAND-PALETTE.md#command-palette) — ⇧⌘P for commands, tabs, connections, snippets and workspaces | Available |
| [Quick Terminal](docs/COMMAND-PALETTE.md#quick-terminal) — Control + backtick toggles a live drop-down terminal across Spaces | Available |
| GPU-accelerated terminal (Metal via libghostty) | ✅ |
| Tabs — rename, pin, tag with a color, drag-reorder, per-tab close, +, ⌘1–⌘9, middle-click close | ✅ |
| Last-command exit dots and optional coding agent icons for the selected pane in each tab | ✅ |
| Secure Keyboard Entry and per-pane read-only locks | ✅ |
| Equal-width tabs shrink to 120 points, then scroll by whole tabs with arrows, gestures or edge dragging | ✅ |
| Split panes — ⌘D / ⌘⇧D, ⌘[ / ⌘], click-to-focus | ✅ |
| Custom split view — 8pt grab area, hover highlight, double-click to equalize, smooth proportional resize | ✅ |
| Drag-to-resize splits with a per-pane minimum so dividers can't squash a pane into a sliver | ✅ |
| Nested splits balanced correctly at any depth | ✅ |
| Zoom Focused Pane (⇧⌘Return) and Equalize Splits (⌃⌘=) | ✅ |
| Link preview and pointer on ⌘-hover, verified URL schemes on ⌘-click | ✅ |
| Jump to previous/next prompt (⌘↑ / ⌘↓) and select command output with shell integration | ✅ |
| OSC 9;4 progress, error, pause and indeterminate bars with Reduce Motion support | ✅ |
| Divider positions persist across tab switches *and* app relaunch | ✅ |
| Find in scrollback (⌘F) | ✅ |

**View → Zoom Focused Pane** fills the tab until you toggle it again. Hidden panes keep running. Switching tabs preserves zoom, and saving the session preserves the original split layout. Splitting, equalizing or closing the zoomed pane returns to the full layout. Equalize gives adjacent panes along the same axis equal space.

**View → Select Command Output…** lets you click an output block to select it. Esc cancels. You can also ⌘-triple-click the output directly. Prompt commands become available after the shell reports a completed command and stay disabled while a program captures the mouse. Local zsh, fish and modern Bash support Ghostty shell integration. Apple’s `/bin/bash` lacks automatic integration. Remote shells need their own prompt markers. Set shortcuts in **Settings → Keyboard**.

Hold ⌘ over a link to preview its destination. ⌘-click opens HTTP, HTTPS, mailto and validated SSH URLs. File paths and other schemes are ignored.

### SSH & connections

**File → Security Keys…** sets up [YubiKey SSH](docs/SSH.md#yubikey-and-piv) in PIV slot 9A with selectable PIN and touch policies. Review existing keys and saved references before replacing a key. Start with a spare key and a test server.

| Feature | Status |
|---|---|
| Saved SSH connections + ⌘K Quick Connect palette (dismisses on click outside) | ✅ |
| Connections sidebar (⌘S) — folders, drag-reorder, double-click to open as new tab | ✅ |
| SSH jumphost / ProxyJump support per connection (with the `env`-prefix workaround for libghostty's `exec -l` argv[0] mangling) | ✅ |
| A single connection can opt into multiple workspaces — manage memberships from the Connections settings | ✅ |

[SSH pane guide](docs/SSH.md) covers disconnects, transfers, tunnels, snippets and broadcast input.

| Action | How |
|---|---|
| Reconnect a disconnected saved pane | ⌘R or the terminal header |
| Insert quoted paths or upload files | Drop, or ⌥-drop for SFTP to a saved SSH pane |
| Configure local, remote or SOCKS forwards | Edit the connection → Port Forwards |
| Start or stop a tunnel without a shell | Sidebar contextual menu |
| Insert a global or connection snippet | ⇧⌘S |
| Broadcast input to writable panes in the current tab | ⇧⌘B |

#### SSH compatibility

Saved connections and plain `ssh host` in a Ghostty-integrated shell use **Automatic** by default. On the first login, Gastty checks for `xterm-ghostty` and uses `tic` to install a missing entry under the remote user’s `~/.terminfo`. Setup and login normally share one SSH connection. Gastty respects your SSH multiplexing settings. With `ControlPath none`, the first login may prompt twice because setup needs a separate connection. The login uses the account’s normal shell. If installation fails, Gastty uses `xterm-256color`. The server controls whether it accepts `COLORTERM`, `TERM_PROGRAM`, and `TERM_PROGRAM_VERSION` through `AcceptEnv`.

When native SSH prompts are active, Gastty asks before trusting a new destination or an explicit saved jump host that uses a separate identity via `ProxyCommand`. It preserves `StrictHostKeyChecking yes`. OpenSSH creates its own client for `-J` routes and does not forward the destination’s host-key setting. Set `StrictHostKeyChecking ask` or `yes` for each of those jump hosts in `~/.ssh/config`.

Gastty caches successes for 30 days and fallbacks for one day in `~/Library/Caches/com.hampusaberg.Gastty/ssh`. After rebuilding a host, choose **Check on every login** in the connection editor to refresh the cache. For appliances or accounts that disallow remote commands, choose **Always use xterm-256color** to skip setup entirely.

Gastty leaves existing remote terminfo entries in place because it cannot tell whether you customized them. Checking again after an upgrade will still use a working older entry, which may lack newer capabilities such as Ghostty 1.4’s overline controls (`Smol` and `Rmol`).

In Bash, zsh, and fish, an existing `ssh` function takes precedence over Gastty’s wrapper. To disable the wrapper for typed commands, set `shell-integration-features = no-ssh-env,no-ssh-terminfo` in your Ghostty config. To keep environment forwarding, set `shell-integration-features = ssh-env,no-ssh-terminfo` to skip installation. Use `command ssh` to bypass the shell function. Ghostty skips automatic integration for Apple’s `/bin/bash`. You can source `"$GHOSTTY_RESOURCES_DIR/shell-integration/bash/ghostty.bash"` manually in that shell.

After a Debug build, run `./scripts/test-ssh-compat/run.sh` with Docker running. It creates temporary SSH targets on loopback ports, checks saved connections and interactive zsh logins, and removes the containers, network, keys, and test cache on exit.

### Workspaces
| Feature | Status |
|---|---|
| Workspace picker at the end of the tab strip or the top of the sidebar | ✅ |
| Per-workspace saved connections, folders, and open tabs/splits | ✅ |
| Picker grid of 24 curated SF Symbols when creating or renaming a workspace | ✅ |
| Window frame preserved across workspace switches | ✅ |
| Bootstrap "Default" workspace can be renamed + re-iconed but never deleted | ✅ |
| Connections settings has "This Workspace / All Connections" view modes with workspace badges per connection | ✅ |

### Appearance & settings
| Feature | Status |
|---|---|
| Settings panel — font, ligatures, size, cursor, opacity, blur and automatic light/dark theme pairs | ✅ |
| Theme browser — searchable across **all 512 bundled themes**, with per-row colour preview swatches parsed from the theme file | ✅ |
| Theme-aware chrome — tab bar, sidebar, and onboarding tint to match the active theme + opacity + blur | ✅ |
| [Welcome tour](docs/ONBOARDING.md) — try top tabs and sidebar rows live, choose a theme, explore SSH and review your shortcuts. Reopen from **Help → Show Welcome Tour…** | Available |
| Bundled app icon + custom About panel | ✅ |

Choose **Settings → Appearance → Match system appearance** to select a light and a dark theme. A theme in your Ghostty config takes priority. Use **Gastty → Open Ghostty Config…** and **Reload Config** (⇧⌘,) to edit and apply it.

Right-click a tab to pin it or change its color. The saved connection editor also offers a default tab color. **Gastty → Secure Keyboard Entry** enables protection while Gastty is active. **View → Read-Only Pane** blocks input to the selected terminal. See [Appearance, tabs and input](docs/APPEARANCE.md) for indicator meanings, shortcut behavior and detection limits.

### Lifecycle & UX
| Feature | Status |
|---|---|
| Command-finished notifications when the user isn't looking (≥ 5 s threshold, suppressed when the pane is focused) | ✅ |
| Background bell and OSC 9/777 attention dots, cleared on focus | ✅ |
| macOS alerts for unfocused panes via OSC 9/777, limited to one every five seconds across the app | ✅ |
| OSC tab-title updates from the shell (debounced 80 ms so zsh-theme bursts don't cause flicker) | ✅ |
| **Session restore** — windows, tabs, splits, divider ratios, and working directories survive relaunch | ✅ |

A pane’s progress bar disappears on an explicit removal or after 15 seconds without an update. A bell silently marks a background tab or a tab in an inactive window. The front tab ignores bells and desktop alerts from all its panes, including those hidden by zoom or behind Find. Desktop alerts require macOS notification permission. Set `desktop-notifications = false` in Ghostty config to ignore OSC 9/777 alerts.

## Layout

```
project.yml                       XcodeGen config
.github/workflows/                CI + Release pipelines
.github/dependabot.yml            Auto-PRs for actions & submodule bumps
.swiftlint.yml                    Lint rules (enforced in CI)
scripts/build-libghostty.sh       Builds the xcframework + resources
scripts/bench/                    Terminal benchmark harness and its unit tests
vendor/ghostty/                   Submodule pinned to ghostty-org/ghostty
Frameworks/                       Generated xcframework (gitignored)
Resources/
  default.conf                    Bundled defaults loaded before user config
  gastty-ssh                      SSH launcher, host confirmation and terminfo negotiation
  terminfo/                       Build-script generated (gitignored)
  ghostty/                        Build-script generated (gitignored)
Sources/Askpass/                  GasttyAskpass executable for OpenSSH prompts
Sources/Auth/                     Authenticated messages shared by the app and helper
Sources/TerminalApp/
  TerminalApp.swift               @main + Settings scene
  AppDelegate.swift               Menu bar, window/tab lifecycle, app icon, onboarding launch
  TerminalWindowController.swift  Per-window: tab bar + surface + sidebar + chrome
  GhosttyRuntime.swift            Singleton libghostty app + callbacks (incl. command-finished)
  SurfaceHostView.swift           NSView hosting a ghostty_surface_t
  SurfaceInput.swift              Mouse + keyboard forwarding (PUA function-key carve-out)
  SurfacePresentation.swift       Window visibility and pane focus
  TerminalContent.swift           Link handling, title filtering and paste previews
  Session.swift                   Tab model (owns a SplitNode tree)
  Splits/SplitNode.swift          Binary tree of surfaces + custom NSView split view (hover, equalize, ratio persistence)
  TabBar/                         Custom tab bar (drag-reorder, rename, per-tab close)
  SavedConnections/               Connection store (global + per-workspace refs), folders, sidebar (⌘S), Quick Connect (⌘K)
  SecurityKeys/                   Security key UI, device access and SSH key installation
  Settings/                       AppSettings, settings window, searchable theme browser
  Onboarding/                     First-run welcome flow
  Workspaces/                     Workspace store + per-workspace persistence, switcher pill, icon/name editor
  Search/SearchBar.swift          ⌘F find bar
  Persistence/AppPersistence.swift Session-restore state schema + IO
  Persistence/PrivateStorage.swift Private directories, reads and atomic file replacement
```

## Distribution

Pushing a version tag such as `v0.7.11` starts the [release workflow](.github/workflows/release.yml). Published releases require Developer ID signing and Apple notarization. The workflow builds an Apple Silicon (arm64) app, signs Sparkle and its helpers before the hardened app with `Terminal.entitlements`, and verifies that library validation is enabled. It notarizes, staples and verifies the app and then the signed DMG. Sparkle signs the final DMG and the workflow verifies the signature against the app's public key before publishing.

Tag pushes on forks have the same requirements. With no signing secrets, use **Run workflow** to produce a `-unsigned-test.dmg` artifact. Manual runs never publish a release or update the appcast. A tag build fails before checkout if any of these secrets are missing.

| Secret | Purpose |
|---|---|
| `MACOS_CERTIFICATE` | base64-encoded `.p12` Developer ID Application cert |
| `MACOS_CERTIFICATE_PWD` | password for the `.p12` |
| `MACOS_KEYCHAIN_PASSWORD` | scratch password for the temp keychain |
| `MACOS_NOTARIZATION_USER` | Apple ID for `notarytool` |
| `MACOS_NOTARIZATION_PWD` | app-specific password |
| `MACOS_NOTARIZATION_TEAM` | Team ID |
| `SPARKLE_PRIVATE_KEY` | Base64 EdDSA private key matching `SUPublicEDKey` |

## Contributing

Branch off `main`, run `xcodegen` after pulling, and submit a PR. The project layout uses `project.yml` (no checked-in `.xcodeproj`) specifically so new source files don't cause merge conflicts. Every PR runs the CI workflow above; the build must pass before merge.

## Roadmap

Open items live in [Issues](https://github.com/hampusaberg/Gastty/issues). PRs welcome (see [CONTRIBUTING.md](CONTRIBUTING.md)).

The original Phase-1 plan is done. Everything that started life as a "would be nice" — pane minimums + depth-3 nesting fix, divider persistence, command-finished notifications, searchable 512-theme browser, workspaces with cross-workspace connections, scrollable tab strip, and the custom split view — has shipped. What's left is a single deferred item:

### Nice-to-have / deferred
- **Full `NSTextInputClient` (IME)** — proper CJK composition, dead keys, emoji-picker integration. Required for typing in Chinese / Japanese / Korean and for the press-and-hold accent menu. ASCII / Latin typing already works perfectly without it, so this is deferred unless a non-ASCII user shows up needing it. The full implementation pattern (mirroring Ghostty's `NSTextInputClient` extension on `SurfaceView_AppKit.swift`) is ~300 lines plus careful per-IME testing.

## License

Built on libghostty (MIT). Application source code under MIT.
