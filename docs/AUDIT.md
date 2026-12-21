# Gastty audit · 2026-12-16

Baseline `b438cee`. Locations below use that revision and are relative to
`Sources/TerminalApp/` unless they start with a repository path. Scope includes
all 33 Swift files, build and release scripts, resources, project and workflows.
Ghostty review is limited to the pin, build requirements and public header.
Priorities group by implementation effort. M1, H1 and H2 were the initial priorities for data loss and credential exposure.

## Quick wins

| ID / status | Location | Problem → fix | Expected impact / risk |
|---|---|---|---|
| Q1 Done | project.yml:24, .github/workflows/ci.yml:65 | CI lacked tests. Add a hostless XCTest bundle to the generated scheme and run it in CI. | Catch config, session and model regressions without launching shells. Low, keep test products out of Release. |
| Q2 Done | Settings/AppSettings.swift:35–50, Settings/SettingsWindowController.swift:174 | Large valid JSON numbers can trap during Int conversion. Bound restored values to UI ranges and isolate invalid fields. | Prevent a launch crash and preserve other preferences. Low, out-of-range manual values change. |
| Q3 Done | GhosttyRuntime.swift:59, SurfaceInput.swift:15–28 | Callback accesses the surface member before checking its union tag. Modifier-only events also reach text extraction. Guard both boundaries. | Keep app actions and non-text events out of surface/text-only paths. Low, check real input. |
| Q4 Done | AppDelegate.swift:711,789, Settings/KeyboardShortcutsView.swift:123 | Explicit nil targets become the delegate, which lacks the zoom selectors. The shortcut recorder also force-unwraps an optional symbol. Route through AppKit, exclude contextual actions from the delegate-only monitor and supply a fallback. | Restore menu zoom without spurious diagnostics. Low, verify key-window focus. |
| Q5 Done | SavedConnections/ConnectionsWindowController.swift:225–278 | Context rename edits the selection instead of the clicked folder. Five sheet paths unwrap the window. Pass the clicked item and guard the parent. | Avoid editing another record. Low, preserve toolbar selection behavior. |
| Q6 Done | .github/workflows/release.yml:145–165 | DMG creation errors are suppressed and publication precedes file checks. Skip Finder styling on headless runners and require a verified disk image. | Prevent empty releases. Low, previously tolerated packaging failures will stop a tag. |
| Q7 Done | TerminalWindowController.swift:69–83, TabBar/TabBarView.swift:277–314,333, Session.swift:29 | Double tab-bar attachment, duplicate deferred scrolling, full-tree reinstallation on reselect and all-title rewrites. Limit work to actual selection/title changes. | Fewer AppKit mutations. Low, reselect must still restore keyboard focus. |
| Q8 Done | Settings/KeyboardShortcutsView.swift:250 | A retained Settings window could keep consuming all app keystrokes while recording. Cancel when detached, superseded or no longer key, and pass unrelated events through. | Avoid lost terminal input. Low, recording now cancels on focus loss. |
| Q9 Done | Splits/SplitNode.swift:307–321 | The overlay divider reserved a phantom point at exactly 160 pt. Drag started at the saved fraction even after layout clamped it. Share the actual bounds between drag and layout. | Remove initial dead travel and preserve two 80 pt panes. Low, retain relaxed behavior in narrower splits. |

## Medium

| ID / status | Location | Problem → fix | Expected impact / risk |
|---|---|---|---|
| M1 Done | SavedConnections/ConnectionStore.swift:369–417,495–551 | With no global file the migration overwrites unreadable or v3 workspaces with empty v3 data. Interrupted migration can replace v2 before a successful global write. Read v1 arrays and v2 including missing isJumphost, commit global first and preserve invalid files. H2 keeps unreadable formats protected even during explicit edits. | Keep the only copy of connection records. Medium, exercise partial failure and relaunch with temporary files. |
| M2 Done | SavedConnections/ConnectionStore.swift:71–112, SavedConnections/QuickConnectPanel.swift:192 | Every filter resolves every ref by linear scan. Folder ancestry also runs forever on a pre-existing cycle. Index by ID and bound traversal. | Preserve ref order and skip missing IDs. Medium, verify invalidation on record edits and removal. |
| M3 Done | Search/SearchBar.swift:95–115, TerminalWindowController.swift:351,521 | Dismiss leaves keyboard focus in limbo, switching tabs leaves Find attached to a detached surface, reactivation steals field focus. End search on detach and respect field editors. | Predictable typing after Escape and app switching. Medium, verify responder changes. |
| M4 Done | TabBar/TabBarView.swift:151,380,494–548, TabBar/TabItemView.swift:125 | Common-mode 60 Hz timer survives lost mouse-up. Animation completion can reinsert a closed tab and share constraints with the next drag. Scope cleanup to each drag. | No orphan timer or stale tabs. Medium, exercise cancellation and overlapping drags. |
| M5 Done | SavedConnections/CredentialStore.swift, SavedConnections/CredentialsWindowController.swift | The rewrite already cached per-row presence checks. Batch them in one asynchronous attributes-only lookup, reuse the cache in the editor and report Keychain write and delete errors before committing UI changes. | Mocked lock, denial and cancellation tests cover unchanged rows and files. Check the sheets with a disposable keychain. |
| M6 Done | SurfaceHostView.swift, SurfacePresentation.swift, Splits/HalfSplitView.swift, Settings/BackdropSlider.swift | Skip identical split frames. Forward changes to backing pixels and scale independently. Recheck displays after wake. Preview opacity and blur in visible windows and commit the latest pair on release or quit. | Geometry and settings tests cover duplicate updates and the final flush. Verify mixed-DPI moves, sleep and drag costs in Instruments. |
| M7 Done | AppDelegate.swift, Settings/NotificationOptions.swift, Onboarding/OnboardingWindowController.swift | Show the tour before checking the release feed. Offer updates inline. Request permission only from Settings → Notifications. Flush the exact conflict scan immediately or when the first terminal is available. | Verify first launch, authorization and signed Sparkle updates in a fresh macOS account. |
| M8 Done | AppDelegate.swift:522, TerminalWindowController.swift:531, GhosttyRuntime.swift:212 | The SwiftUI delegate proxy can prevent window cleanup. Visibility filters risk losing minimized sessions. Detached background tabs lack a window for close/title callbacks. Route events through session ownership and base termination on live controllers. | Avoid lost windows and stale tabs. Medium, test last-window, workspace-switch and background-exit sequences together. |
| M9 Done | AppDelegate.swift:12, Session.swift:4, GhosttyRuntime.swift:211, SavedConnections/QuickConnectPanel.swift:5, Workspaces/WorkspaceEditor.swift:12 | UI helpers had no explicit main actor, including editor and animation callbacks. Isolate UI types and main-queue runtime handlers. | Narrow concurrency migration. Medium, C callbacks still need lifetime review under H4. |

## Harder / bigger

| ID / status | Location | Problem → fix | Expected impact / risk |
|---|---|---|---|
| H1 Done | SavedConnections/AskpassSession.swift, SavedConnections/SavedConnection.swift, Sources/Auth/AskpassSocket.swift, SSHModels/SSHTemporaryFiles.swift | The rewrite removed the plaintext script and quoted arguments, but still exported the prompt key. Use a peer-checked Unix socket, keep arguments in arrays until the required shell boundaries and reclaim stale session files on launch. | Helper round trips, rejected peers, literal paths, cleanup and local Docker SSH cases covered. Check native prompts with a disposable login. |
| H2 Implemented, GUI verification pending | Persistence/JSONFile.swift, Persistence/PrivateStorage.swift, Workspaces/WorkspaceStore.swift, SavedConnections/CredentialStore.swift | Coordinate saves across instances, protect damaged or newer data, preserve symlink targets and report failed writes. Journal imports and removals. Roll back credential failures and skip onboarding during recovery. | Temporary-directory tests cover concurrent edits, recovery retention, permissions, failed writes and interrupted deletion. Keychain ordering uses mocks. Verify the panel and side-by-side builds in an isolated profile. |
| H3 Done | vendor/ghostty, scripts/install-zig.sh, scripts/build-libghostty.sh | Gastty pins Ghostty v1.4.0 at `83fb95624` and uses Zig 0.17.0 for the arm64 build. | The [evaluation](PERFORMANCE.md) records fewer idle wakeups and faster bulk output, with slower numbered-line output. |
| H4 Deferred | project.yml:5–14, Info.plist:27, scripts/append-appcast-entry.py | macOS 13 remains aligned with the feed. Swift 5.10 in the spec emits -swift-version 5. This compatibility mode has no explicit complete concurrency checks. Keep deployment floor, stage isolation for UI stores and C callbacks before Swift 6. | Preserve compatibility. High, test oldest supported OS and triage strict diagnostics before enforcement. |
| H5 Deferred | project.yml:20–22, .github/workflows/release.yml:170–179, .github/workflows/ci.yml:38,47, .github/workflows/release-notes.yml:37 | Sparkle floats from 2.6.0 within 2.x (resolved 2.11.0 locally) while CLI uses 2.9.2. Align both to a tested [Sparkle 2.11.0](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0). Checkout v6 and cache v5 trail [checkout 7.0.1](https://github.com/actions/checkout/releases/tag/v7.0.1) and [cache 6.1.0](https://github.com/actions/cache/releases/tag/v6.1.0). [Upload v7](https://github.com/actions/upload-artifact/releases/tag/v7.0.2) and [release v3](https://github.com/softprops/action-gh-release/releases/tag/v3.0.6) track current majors. | Reproducible releases. Medium to high, exercise hosted runners, submodule checkout, cache restore and a signed upgrade before switching. |
| H6 Done | AppDelegate.swift, SurfaceInput.swift, SurfaceTextInput.swift, TerminalTextInput.swift, TerminalKeyBindings.swift, GhosttyRuntime.swift, ClipboardDecision.swift, Resources/default.conf | Use NSTextInputClient for composition and broadcast committed text. Prefer terminal selections, repeat held letters by default and suppress input-source switches. Respect menu ownership, binding flags, sequences and key tables. Preview clipboard reads, deny prompts for reads in locked panes and resolve pending confirmations once. | High. Live checks remain for repeat, IMEs, menu validation and clipboard disclosure. See [text input and clipboard](APPEARANCE.md#text-input-and-clipboard). |

No persistent strong cycle was established in the inspected session, split parent,
view delegate or monitor links. The main recurring timer found belongs to tab
dragging. Programmatic-only coder traps and the short-circuited focus candidate
unwrap in Session.swift:189 have no demonstrated failure path.

## Review follow-ups

* H2 · December 21. A workspace merge keeps the open workspace and clears any pending deletion for it. A missing switch destination leaves the current selection unchanged. Only an explicit switch sends switch notifications. Workspace changes reach connection observers after unlocking and before the switch completes. Tests cover recreated layouts, stale state handles and conflicting deletions that would leave an empty index.
* H2 recovery cleanup reuses matching loose copies without queuing work. It gives the latest copy precedence over future timestamps, hashes and encodes outside the storage lock, then checks the loose files and archive identity again before replacing or removing files.
* H1 and H2 credential transactions coordinate through a separate file lock. A dispatch queue handles metadata reads, writes and rollback, and a serial Keychain queue handles password operations. Tests use mock Keychain calls and temporary files. GUI checks for the recovery panel, live sessions and password sheets remain pending.

* Q7 and M4 now attach the surface container once and resolve the tab stack's
  layout after interrupting a settle animation. Finishing a drag also clears
  animations from the lifted tab before returning it to the stack. Tab and
  sidebar completions each capture the controller or view weakly once.
* Q4 documents registry-based menu routing. Q8 enters recording mode only
  after finding a window. M8 assigns the session owner before adding each
  new or restored tab, including background tabs that have never been active.
* M1, Q6 and Q9 follow-up results and remaining limits are recorded below.
* M1 now resolves the parent directory before following a dangling relative
  link. A retry reuses the backup for each unchanged target, and deleting the
  last failed workspace clears the warning if no global write is pending.
  The app installs the save warning handler after opening the initial terminal
  windows, including after first-run onboarding. It activates Gastty before
  showing the alert and drops failures resolved before the handler was ready.
* SSH compatibility follow-up to `6672ac8` covers the generated shell wrappers
  and the Docker suite. Elvish and Nushell fall back to plain `ssh` when the
  launcher is missing. The fish fallback check silences both streams of
  `ssh -V`. The stale socket tests now include ControlMaster `ask` and
  `autoask` alongside `yes` and `auto`.

## Verification

On an arm64 Mac with Xcode 26.6, install the Metal toolchain if
`xcrun metal --version` reports a missing component. Build the pinned
framework with the README steps, then run from the project root.

```sh
xcodegen
xcodebuild -project Gastty.xcodeproj -scheme Gastty -configuration Debug \
  -derivedDataPath build/ -destination 'platform=macOS' build test
./scripts/smoke-appkit.sh
# Requires Docker and macOS Expect
./scripts/test-ssh-compat/run.sh
```

* Each implementation group passed Debug build and the then-current suite.
  The latest review follow-up passed 23 tests with zero failures. Only the test
  target requires macOS 14 for the installed XCTest libraries. The application
  still targets 13.
* Q1–Q3 and Q9 have regression coverage for legacy splits, frame round trips,
  appcast parsing, partial and extreme settings, key event types and split
  boundaries. The hostless suite now drives the actual HalfSplitView divider
  on both axes after a resize and at 160 pt, checking pane frames and the
  ratio callback. AppKit logged an AppIntents registration error for
  `com.apple.linkd.autoShortcut` during that passing test. Q3 reproduced an
  AppKit exception reading characters on a synthetic Shift change before the
  guard. The same event passed afterward.
* M1–M2 use temporary fixtures for v1/v2 merging, v3 preservation, unknown
  versions, malformed global retry, explicit-edit backup, index invalidation,
  missing references and a pre-existing parent cycle. Review tests reproduced
  lost legacy records on relaunch after a folder edit and premature workspace
  writes during add and removal. Migration and later edits now queue workspace
  saves until the global write succeeds. Migration waits for an unreadable
  global file to be removed or repaired. Global records win ID collisions.
  Explicit edits back up protected files before replacement. Backups and
  atomic writes follow symlinks. Tests check the global file and v3 workspace
  before relaunch, same-session recovery, relative links with present and
  missing targets, and a fresh warning after a successful retry.
  Four further tests cover a dangling `../shared.json` inside a symlinked
  directory, delayed warning delivery and recovery, deletion of the only
  failed workspace, and an immutable file. The last case produced three
  backups before the fix and one after retry and recovery. The hostless
  tests exercise the warning callback. The signed Sparkle flow remains untested.
* Running `scripts/adapt-ssh.py` twice on the pinned integration files produced
  identical output. Elvish 0.21.0 and Nushell 0.117.0 passed checks with the
  resource variable unset, empty, pointing to resources without a launcher,
  and pointing to a launcher under a path containing spaces.
  The Docker suite passed all 71 checks. For both confirmation modes a failed
  probe made one attempt and left no cache. A temporary askpass helper answered
  the persistent master's confirmation requests outside Expect's terminal.
  Setup and two logins used one authentication per host. Cleanup left no test
  containers, networks or temporary directories.
* M1 logs each deferral and warns once per failure episode with the affected
  path and any backup made before the write failed. The next edit and
  applicationWillTerminate retry pending writes. In a separate temporary
  AppKit harness, a directory blocking the global file produced two log
  entries and one NSAlert with the file path. After removing the directory
  and calling the quit handler, a fresh store loaded both queued edits.
  Pending edits are lost if the final write still fails. Disk exhaustion,
  multi-file transactions and conflicting duplicate IDs remain open.
* The optional AppKit script replaces the entry point in a temporary copy
  of the Debug bundle, sets a temporary home and opens local terminal windows.
  Q3–Q5, Q7–Q8, M3–M4 and M8 passed modifier forwarding, zoom selector
  dispatch, folder sheet targeting, tab focus and title coalescing, recorder
  cancellation, Find dismissal, overlapping drags, closing a lifted tab,
  detached title/exit and hidden-window snapshots. The follow-up checks zoom
  through the key window's responder chain, every restored tab's owner before
  switching tabs, a re-grab while scrolled, and a detached recorder click.
  Calling `NSWindow.close()` now exercises the delegate's notification observer
  and reduces the saved window count from two to one. Closing a lifted tab had
  also raised an NSStackView exception during development. The smoke run
  emitted a system sandbox-extension diagnostic for the temporary app and
  exited successfully. Some callbacks still run directly, so repeat full GUI
  launch, workspace switching, wake and last-window quit before shipping.
* Q6 passed actionlint 1.7.12. Homebrew create-dmg 1.3.0 exits with status
  64 on Finder script failure before finalizing the image. The workflow uses
  `--skip-jenkins` to omit custom window and icon placement, checks for the
  file and runs `hdiutil verify`. The local arm64 Release DMG passed verification
  and mounted with the Gastty executable and Applications link. Hosted workflows,
  universal packaging, notarization and update delivery were not run.
* Debug and native arm64 Release builds succeeded. Both emit Xcode's existing
  AppIntents metadata skip. Release also emitted two Ghostty archive symbol
  warnings for ImFontConfig and ImGuiStyle, reproduced from b438cee with the
  same framework. SwiftLint passed with the same 39 warnings as baseline.
  M9 strict-concurrency diagnostics are counted separately below.

## Measurements

* On arm64, Xcode 26.6, Swift 6.3.3, `scripts/benchmark-connections.sh dbd136c`
  and `scripts/benchmark-connections.sh` compile with -O and time 21 warm filters
  per synthetic workspace in reverse reference order. Median milliseconds before
  → after were 0.189 → 0.112 at 100 records, 15.473 → 0.845 at 1,000 and
  380.629 → 3.058 at 5,000. The benchmark excludes decoding, first index
  construction and table rendering. The index adds O(n) storage.
* In an isolated Debug AppKit harness, compare the first leaf's superview
  identity before and after each of 100 calls to activateTab(at: 0) on
  a two-pane active tab. Q7 reduced replacements from 100 to 0.
  The metric counts view rebuilds.
* With Swift 6.3.3, `swiftc -typecheck -swift-version 5 -DDEBUG -strict-concurrency=complete`
  on app sources counted 535 source warning lines at b438cee and 10 after M9.
  A separate Xcode Debug build with SWIFT_STRICT_CONCURRENCY=complete
  succeeded with 14 distinct Swift diagnostics, including deinitializers.
  Review mutable singleton stores, clipboard callback thread affinity, deinit
  isolation and completion captures before enforcing Swift 6.
