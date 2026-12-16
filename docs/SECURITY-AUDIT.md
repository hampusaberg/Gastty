# Gastty security hardening record

17 December 2026 · Baseline `8574ce9` · macOS 27.2 arm64 · Xcode 26.6

This review covers app-level controls and compatibility tests. Severity indicates the priority of the control. This record makes no claim of exhaustive vulnerability discovery, exploit testing or dependency advisory clearance. Ghostty internals and the separate security-key and askpass implementation are outside the tested scope. See the [reporting policy](../SECURITY.md) for private disclosure.

## Trust boundaries

- A local shell runs with the user's account privileges. Gastty must support normal shell tools, SSH, project directories and user configuration. A separate local user should have no access to Gastty's private state. File modes cannot isolate programs running as the same user.
- Terminal output can supply titles and link destinations. Clipboard access and handoff to other apps require a separate policy. A saved workspace's display name is independent of its UUID on disk.
- Fork pull requests run build and test jobs. Publishing requires repository write access. Update metadata guides version selection and the app's public key authenticates downloaded archives.

## Controls and status

Swift paths below are relative to `Sources/TerminalApp/`. Line numbers refer to the hardened revision.

| Severity | Location | Scenario and control | Status |
| --- | --- | --- | --- |
| High | `Terminal.entitlements:5–8`, `project.yml:52,60` | Limit runtime exceptions in the process that owns the terminal UI. Removed the DYLD environment, JIT and unsigned executable memory exceptions. Disabled Xcode's debugger entitlement injection in Release. | Fixed and launch-tested |
| High | `Terminal.entitlements:7` | An ad hoc hardened host needs the library validation exception to load the embedded Sparkle framework. See the signing decision below. | Deferred for signed distribution |
| High | `Info.plist:39–43`, `.github/workflows/release.yml:173–188,232`, `scripts/verify-update.swift:14` | The release job signs the DMG with the pinned SwiftPM tool via stdin. CryptoKit verifies the result against the built app's public key before GitHub release publication. The existing feed and archive URLs use HTTPS. | Fixed and locally verified |
| High | `.github/workflows/ci.yml:27,41`, `.github/workflows/release.yml:31,65`, `.github/workflows/release-notes.yml:28,36` | CI has read-only contents access and checkout does not persist credentials. Workflows pin actions to commits. Release tags enter shell steps through environment variables and pass format checks. Publication runs on tag pushes. | Fixed, local syntax checks passed |
| Medium | `scripts/append-appcast-entry.py:36–50,93–115` | New entries require HTTPS, a version, a positive build and length, and a 64-byte signature. ElementTree escapes text and attributes. A retry with different archive metadata stops before publication. | Fixed, two Python tests passed |
| Medium | `Resources/default.conf:30–33`, `GhosttyRuntime.swift:174,191,257` | OSC 52 reads default to deny and writes to allow. Libghostty flags unsafe pastes. A focused native sheet handles confirmation, defaults to Cancel and rejects requests for inactive panes. Bracketed paste keeps Ghostty's normal behavior. Users can override defaults. | Fixed, AppKit sheet cancellation tested |
| Medium | `GhosttyRuntime.swift:111,129,141`, `TerminalContent.swift:5,22` | Command-click handoff accepts HTTP, HTTPS, mail and SSH links. Other schemes and paths are ignored. Titles are single-line, bounded and stripped of bidi controls. The app supplies command-finished notification text. Generic terminal notification and window-control actions remain unhandled. | Implemented, URL and title policy unit-tested |
| Medium | `SavedConnections/SavedConnection.swift:106,114,137`, `AppDelegate.swift:695`, `TerminalWindowController.swift:102`, `Settings/AppSettings.swift:47` | Both launch paths validate effective connection fields and preserve shell quoting, including spaces and apostrophes in identity paths. Generated theme and font settings stay on one line. | Fixed, unit and SSH compatibility tests passed |
| Medium | `Persistence/PrivateStorage.swift:14,29,48`, `Persistence/AppPersistence.swift:60` | New settings, generated config, workspace, connection, backup and layout files use private atomic replacement. Directories use 0700 and new files use 0600. Existing files are tightened on access where possible. Deep split layouts fail decoding. | Fixed for these stores, tested with migration and malformed data |
| Medium | `Resources/gastty-ssh:81,153,181–196`, `scripts/adapt-ssh.py:36` | The probe selects one of two local TERM values with local expiry. The server's advertised capability is treated as a hint. The cache accepts only known values and numeric expiry, uses a private directory and replaces entries from a unique temporary file. The shell adapter forwards arguments separately. | Fixed, Docker suite passed |
| Info | `SavedConnections/ConnectionsWindowController.swift:95`, `Persistence/PrivateStorage.swift:14`, `Info.plist:1` | The connection outline accepts internal drags. No file-drop command builder or inbound URL scheme is registered by the terminal app. Workspace directory names use UUIDs. | Recorded |
| Info | `.github/dependabot.yml:4`, `project.yml:23`, `vendor/ghostty` gitlink | Weekly Actions updates already configured. Sparkle is pinned to 2.11.0. Ghostty stays at `19e20f7664dc7a755d2d7a16ab545b2503f26caf`. | Inventory verified, advisory review deferred |

CI uses `pull_request` and `push`, with no `pull_request_target` trigger or repository signing secrets in PR jobs. Release and release-notes workflows retain `contents: write` for publication. The separate signing-tool download is gone. The local checks did not publish a release or exercise GitHub-hosted credentials. See [GitHub Actions security guidance](https://docs.github.com/en/actions/reference/security/secure-use) and [Sparkle setup and signature verification](https://sparkle-project.org/documentation/).

## Entitlement evidence

Each row used a fresh plist derived from the baseline. The Debug host was ad hoc signed without the runtime flag. Release used `ONLY_ACTIVE_ARCH=YES` for the supplied arm64 GhosttyKit and had the hardened runtime flag. Successful launches displayed a zsh prompt, 16-point ASCII and Unicode text, `xterm-ghostty` and the SSH integration flags in an isolated configuration.

| Exceptions removed | Debug | Hardened Release | Sparkle information check |
| --- | --- | --- | --- |
| JIT | Pass | Pass | 10 items |
| Unsigned executable memory | Pass | Pass | 10 items |
| DYLD environment variables | Pass | Pass | 10 items |
| Library validation exception | Pass | Framework load failed | Could not start |
| All four | Pass | Framework load failed | Could not start |
| JIT, unsigned memory and DYLD together | Final build passed | Pass | 10 items |

Debug skips the updater in `AppDelegate.swift:45`. For the four compatible Release configurations a temporary hardened test host used the app's plist, the embedded Sparkle framework and `checkForUpdateInformation()`. This exercised feed loading without installing an update. The published 0.7.10 archive (8,493,466 bytes) verified against the checked-in public key and appcast signature. A disposable signing fixture passed verification and failed after modification.

**Signing decision.** The app sandbox remains off to preserve shell and filesystem access. The only enabled runtime exception is `disable-library-validation`. Without it dyld reported different Team IDs for the ad hoc host and Sparkle. Decide whether to require Developer ID signing for distribution. Before removing this exception from signed builds, sign the host and embedded framework with the same team, inspect the final signature, launch the packaged app and test an upgrade on a disposable installation. Keep a working ad hoc build path if local Release builds remain supported. See [Apple's hardened runtime documentation](https://developer.apple.com/documentation/security/hardened-runtime).

## Remaining work

- **Credential handling, deferred.** `SavedConnections/CredentialStore.swift:60,108,150` remains unchanged. The generic-password query uses the bundle identifier and credential UUID. It does not specify accessibility, synchronization or an access group. The JSON model holds credential metadata. The metadata writer still needs to adopt private replacement on the credential branch. After integration, test the native helper with disposable accounts, including cancellation, interrupted sessions and cleanup. No end-to-end assertion about password lifetime or storage is made here.
- **Dependencies, deferred.** Maintainers should record advisory coverage for the exact upstream revisions before release and repeat the compatibility suite on any dependency change. The local tests cover the Apple Silicon build. Intel and Developer ID distribution remain unverified.

## Reproducing the checks

Use the matching prebuilt framework, terminfo and shell resources. Run from a logged-in macOS desktop with Docker available.

```sh
xcodegen
xcodebuild -project Gastty.xcodeproj -scheme Gastty -configuration Debug -derivedDataPath build/ -destination 'platform=macOS' test
scripts/smoke-appkit.sh
scripts/test-ssh-compat/run.sh
python3 scripts/test-appcast.py
xcodebuild -project Gastty.xcodeproj -scheme Gastty -configuration Release -derivedDataPath build/ -destination 'platform=macOS' ONLY_ACTIVE_ARCH=YES build
codesign --verify --deep --strict build/Build/Products/Release/Gastty.app
codesign -d --entitlements - build/Build/Products/Release/Gastty.app
```

The final run passed 29 XCTest cases, the AppKit smoke suite including terminal key echo, 72 SSH checks and two appcast tests. The Docker suite removed its per-run images, containers, network and temporary directory. Debug had no new build warnings. Release retained two pre-existing Ghostty ImGui debug-symbol warnings. The local AppKit harness emitted a nonfatal sandbox-extension diagnostic while running its temporary app. SwiftLint reported the same 39 warnings as the baseline.
