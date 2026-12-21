<p align="center">
  <img src="docs/images/icon.png" width="112" alt="">
</p>

<h1 align="center">Gastty</h1>

<p align="center">A native Mac terminal for local projects and SSH sessions, powered by libghostty.</p>

<p align="center">
  <a href="https://github.com/hampusaberg/Gastty/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/hampusaberg/Gastty?label=download&amp;color=386ac4"></a>
  <img alt="macOS 13 or later on Apple Silicon" src="https://img.shields.io/badge/macOS_13%2B-Apple_Silicon-30343b?logo=apple">
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-56755a"></a>
  <a href="https://github.com/hampusaberg/Gastty/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/hampusaberg/Gastty/actions/workflows/ci.yml/badge.svg"></a>
</p>

![Gastty with compact tabs, saved connections and three panes showing a Git history, tests and a service monitor](docs/images/hero.webp)

## [Download Gastty for Mac ↓](https://github.com/hampusaberg/Gastty/releases/latest)

Requires **macOS 13 Ventura or later** on an **Apple Silicon Mac**. Gastty isn’t notarized by Apple yet, so macOS asks you to approve it the first time you open it.

### Install

1. Open the [latest release](https://github.com/hampusaberg/Gastty/releases/latest) and download the **.dmg** file under **Assets**.
2. Open the disk image, drag **Gastty** to **Applications**, then eject the disk image.
3. Launch **Gastty** from Applications. If macOS blocks it, click **Done**, open **System Settings → Privacy & Security**, scroll to **Security** and click **Open Anyway**. You only need to do this once.
4. The [welcome tour](docs/ONBOARDING.md) lets you try tab layouts, pick a theme and review shortcuts. Choose **Start Using Gastty** to save your choices, or **Skip** to open a terminal with the defaults. Revisit it from **Help → Show Welcome Tour…**.

**Updates** arrive through Sparkle. Gastty checks automatically by default. Choose **Gastty → Check for Updates…** to check manually.

**To uninstall**, quit Gastty and move it from Applications to the Trash. This leaves your [settings and workspaces](#configuration) in place.

## Status

The December 21 checks passed **418 XCTest cases** and **97 Docker SSH checks**. The Release app and askpass helper are arm64 only. Complete concurrency checking is enabled in Swift 5 language mode. See the [audit follow-up](docs/AUDIT.md) for pending live checks.

The [welcome tour](docs/ONBOARDING.md) opens while Gastty checks for updates. Enable background alerts in **Settings → Notifications**. [Opacity and blur](docs/APPEARANCE.md) preview live and save on release or quit. Menu shortcuts follow your keyboard layout, including layouts that switch to QWERTY when you hold Command. [Quick Terminal](docs/COMMAND-PALETTE.md#quick-terminal) pauses its global shortcut if switching layouts causes a conflict.

Terminal panes and the Quick Terminal use [macOS text input](docs/APPEARANCE.md#text-input-and-clipboard) for dead keys, input methods, Character Viewer and Dictation. Held letters repeat by default. Broadcast sends committed text to writable peers. Native confirmation sheets preview unsafe pastes and clipboard text requested by programs.

Zoom In accepts **⌘+** and **⌘=** by default. On French AZERTY, Gastty recognizes [number-row shortcuts](docs/APPEARANCE.md#keyboard-layouts) with or without Shift across Gastty windows. Changing or clearing a menu shortcut frees the old combination for Ghostty bindings and terminal programs.

If another copy of Gastty deletes your [open workspace](docs/LAYOUT.md#running-two-copies), Gastty keeps it, leaves your sessions running and saves your connection folder edits.

## Features

### Tabs, sidebars and workspaces

Keep tabs beside the window controls or press **⌥⌘S** to move them into the sidebar while your shells keep running. Rich rows show each tab’s working directory or saved SSH host. Pin a tab or give it a color. With shell integration, a green or red dot shows whether the last command succeeded.

![The tab sidebar with project directories, a pinned tab and saved connections grouped by environment](docs/images/sidebar.webp)

[Workspaces and tab layouts](docs/LAYOUT.md) keep related tabs, splits and connection folders together. On relaunch, Gastty restores the layout and opens fresh local shells. Saved SSH panes wait for you to reconnect.

### Split a tab

Press **⌘D** to split right or **⇧⌘D** to split down. The active pane gets an outline and the others dim. Drag a divider to resize, or double-click to balance the panes. **⇧⌘Return** zooms the focused pane and brings the full layout back on the next press.

![A focused test pane beside Git output and above a service monitor](docs/images/splits.webp)

### Command Palette

Press **⇧⌘P** to search commands, tabs, windows, saved connections, snippets and workspaces. Type `> tab` to narrow the results to menu commands, `@ staging` for connections or `# logs` for open tabs and windows.

![The Command Palette filtered to tab commands and their shortcuts](docs/images/palette.webp)

### Quick Terminal

With Gastty running, press **Control + backtick** (the key left of **1** on a US keyboard) to open a terminal below the menu bar from any app. On many European ISO keyboards, press **Control + <** using the key next to left Shift. **Settings → Keyboard** shows the symbol for your current layout.

Press the shortcut again to hide the panel and keep the shell running. Drag either side to adjust the width or the bottom edge to adjust the height. The [Quick Terminal guide](docs/COMMAND-PALETTE.md#quick-terminal) covers focus, Spaces and shortcut settings.

![Quick Terminal with two panes and a resize handle at the bottom](docs/images/quick-terminal.webp)

### SSH and saved connections

Open **File → Connections…** to save hosts, identities and jump routes. Press **⌘K** for Quick Connect or **⌘S** to browse the connections sidebar.

- **Older servers.** Automatic mode checks for `xterm-ghostty`, tries to install missing terminfo for the remote user and falls back to `xterm-256color`. Choose **Always use xterm-256color** to skip setup on restricted hosts. The account keeps its usual login shell.
- **Credentials.** Save a login password in macOS Keychain and choose when to use it for a matching [SSH prompt](docs/SSH.md#credentials-and-prompts). Gastty checks the account and host separately for the jump host and destination. Saved logins without a security key use the `ssh` client on Gastty’s `PATH`.
- **Reconnect.** After a dropped connection, copy any output you need from the pane. **⌘R** replaces it with a fresh session.
- **SFTP.** Hold **Option** while dropping files onto a saved SSH pane. Review the destination before uploading.
- **Port forwards.** Save local, remote or SOCKS forwards with a connection. Choose **Start Tunnel Only** in the sidebar to run them without opening a shell.

For **YubiKey and PIV**, open **File → Security Keys…** to inspect slots, choose PIN and touch policies and install a public key on a server. Replacing a key permanently destroys the previous private key. Read the [setup walkthrough](docs/yubikey-demo/README.md) first and keep a separate login open until you verify access.

[SSH guide](docs/SSH.md) · [Snippets](docs/SSH.md#snippets) · [Broadcast input](docs/SSH.md#broadcast)

### Theme gallery

Open **Settings → Appearance** to browse themes, or choose **Match system appearance** and pick a light and dark pair. The tab strip and sidebar follow the terminal colors.

<p align="center">
  <a href="docs/images/themes-grid.webp">
    <picture>
      <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/themes-grid.webp">
      <img width="644" src="docs/images/themes.gif" alt="The same terminal in TokyoNight Storm, Catppuccin Mocha, Dracula, Gruvbox Dark, Nord, Rose Pine, Catppuccin Latte and iTerm2 Solarized Light">
    </picture>
  </a>
</p>

<p align="center"><a href="docs/images/themes-grid.webp">Compare all eight themes side by side</a></p>

### Fonts, opacity and blur

To match the first screenshot, choose **TokyoNight Storm**, set **Opacity** to **55%** and set **Blur** to **55**. Text stays opaque as you adjust the background. Full screen, Reduce Transparency and Increase Contrast make the window opaque. The light example uses **TokyoNight Day** at 100% opacity.

Choose a monospace font with a live preview, adjust its size in half-point steps and toggle ligatures or thicker text. Gastty includes JetBrains Mono and Nerd Fonts symbols.

<p align="center">
  <img src="docs/images/settings.webp" width="41%" alt="Appearance settings with JetBrains Mono and the opacity and blur sliders">
  <img src="docs/images/light.webp" width="54%" alt="A Git diff and passing tests in TokyoNight Day">
</p>

### Performance

Gastty uses Metal through libghostty and stops rendering hidden panes. In the [Ghostty 1.4.0 evaluation](docs/PERFORMANCE.md), the first window appeared in **193 ms** and the benchmark processed **100 MiB of mixed output in 0.365 s**. One million numbered lines took **1.169 s**, about 11% longer than with the previous engine.

These are medians of three Release trials on an Apple M5 with 16 GiB of memory, using Gastty 0.7.10 with the new engine. The [benchmark methodology](docs/BENCHMARKS.md#what-each-sample-measures) explains the workload and how timing ends on a terminal reply.

## Keyboard shortcuts

Change these [defaults](Sources/TerminalApp/Settings/ShortcutRegistry.swift) in **Settings → Keyboard**.

| Action | Shortcut |
| --- | --- |
| Command Palette | ⇧⌘P |
| [Quick Terminal](#quick-terminal) | <kbd>⌃</kbd> + <kbd>&#96;</kbd> (US) or <kbd>⌃</kbd> + <kbd>&lt;</kbd> (many European ISO keyboards) |
| New window / tab | ⌘N / ⌘T |
| Close pane, tab or window | ⌘W |
| Switch between top tabs and sidebar | ⌥⌘S |
| Split right / down | ⌘D / ⇧⌘D |
| Zoom focused pane | ⇧⌘Return |
| Equalize splits | ⌃⌘= |
| Previous / next prompt with shell integration | ⌘↑ / ⌘↓ |
| Toggle connections sidebar | ⌘S |
| Quick Connect | ⌘K |
| Reconnect a saved SSH pane | ⌘R |
| Snippets | ⇧⌘S |
| Broadcast input to writable panes in this tab | ⇧⌘B |
| Open settings / reload config | ⌘, / ⇧⌘, |

## Configuration

Gastty reads Ghostty configuration files, including `~/.config/ghostty/config`. Choose **Gastty → Open Ghostty Config…** to edit the file selected by libghostty. Press **⇧⌘,** to reload it in open terminals.

A theme in your Ghostty config overrides the theme picker. Gastty applies its font, cursor, opacity and blur settings after your config. See [configuration order and tab indicators](docs/APPEARANCE.md).

Gastty stores `settings.json`, workspace data, connections and snippets in `~/Library/Application Support/com.hampusaberg.Gastty/`. It generates `theme.conf` and `runtime.conf` there from Settings. Saved passwords live in macOS Keychain. Snippets are plain text, so keep secrets out of them.

### Your data

If Gastty can’t read or save a file, or the file needs a newer version, **Gastty Data Recovery** shows the affected path and any backup. Gastty opens terminals even when settings need repair. Changes to affected data may last only until you quit. Choose **Reveal in Finder** and follow the [recovery steps](docs/LAYOUT.md#your-data). Gastty keeps five recent distinct recovery copies per file and a limited archive of older copies. Make a separate backup before attempting repairs.

## Build from source

On an Apple Silicon Mac, install Xcode with the Metal toolchain and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The installer below downloads and verifies Zig 0.17.0 in a private tool directory.

```sh
git clone --recursive https://github.com/hampusaberg/Gastty.git
cd Gastty
zig_dir=$(./scripts/install-zig.sh)
PATH="$zig_dir:$PATH" ./scripts/build-libghostty.sh
xcodegen generate -q
xcodebuild -project Gastty.xcodeproj -scheme Gastty -configuration Debug \
  -derivedDataPath build/ -destination 'platform=macOS' CODE_SIGN_IDENTITY=- build
open build/Build/Products/Debug/Gastty.app
```

Debug builds use ad hoc signing. See [Contributing](CONTRIBUTING.md) for local Release builds, tests and pull requests.

### Layout

- [project.yml](project.yml) defines the Xcode project. [build-libghostty.sh](scripts/build-libghostty.sh) builds the pinned Ghostty submodule and copies its resources.
- [TerminalApp](Sources/TerminalApp) contains the AppKit shell, [window controller](Sources/TerminalApp/TerminalWindowController.swift) and [libghostty integration](Sources/TerminalApp/GhosttyRuntime.swift).
- [Askpass](Sources/Askpass) handles SSH prompts using the message format in [Auth](Sources/Auth).

## FAQ

**Does Gastty run on Intel Macs?**

No. Both the app and its bundled GhosttyKit framework target Apple Silicon.

**Why Ghostty?**

Libghostty handles terminal emulation, text rendering and shell integration. Gastty builds the window, workspace and connection controls in Swift and AppKit.

**Does Gastty collect telemetry?**

Gastty has no built-in usage analytics. It contacts the release feed during first launch and Sparkle checks for updates by default. Your shell and the programs you run can make their own network requests.

**Where can I find logs?**

Open **Console** on your Mac, start streaming and filter by the **Gastty** process. Remove account names, hosts, paths and secrets before sharing diagnostics. Follow [SECURITY.md](SECURITY.md) for private reports.

## Acknowledgements

- [Ghostty and libghostty](https://github.com/ghostty-org/ghostty) for the terminal engine (MIT).
- [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono) (SIL OFL 1.1) and [Nerd Fonts](https://github.com/ryanoasis/nerd-fonts) symbols (MIT, with individual icon licenses). See the [font notices](Resources/Fonts-LICENSE.txt).
- [Sparkle](https://github.com/sparkle-project/Sparkle) for updates ([MIT and third-party notices](https://github.com/sparkle-project/Sparkle/blob/2.11.0/LICENSE)).
- [YubiKit](https://github.com/Yubico/yubikit-swift) for security key support ([Apache 2.0](Resources/YubiKit-LICENSE.txt)).

## License

Gastty is available under the [MIT License](LICENSE).
