# Gastty security hardening record

17 December 2026 · Baseline `43ae772` · macOS 27.2 arm64 · Xcode 26.6

This review covers app-level controls and compatibility tests. Severity indicates the priority of the control. This record makes no claim of exhaustive vulnerability discovery, exploit testing or dependency advisory clearance. Ghostty internals and the separate security-key and askpass implementation are outside the tested scope. See the [reporting policy](../SECURITY.md) for private disclosure.

## Trust boundaries

- A local shell runs with the user's account privileges. Gastty must support normal shell tools, SSH, project directories and user configuration. A separate local user should have no access to Gastty's private state. File modes cannot isolate programs running as the same user.
- Terminal output can supply titles and link destinations. Clipboard access and handoff to other apps require a separate policy. A saved workspace's display name is independent of its UUID on disk.
- Fork pull requests run build and test jobs. Publishing requires repository write access. Update metadata guides version selection and the app's public key authenticates downloaded archives.

## Controls and status

Swift paths below are relative to `Sources/TerminalApp/`. Line numbers and launch evidence refer to the original review. The dependency inventory and controls below include subsequent changes.

| Severity | Location | Scenario and control | Status |
| --- | --- | --- | --- |
| High | `Terminal.entitlements:5–6`, `project.yml:52,60–62` | Removed the DYLD environment, JIT and unsigned executable memory exceptions. Disabled Xcode's debugger entitlement injection in Release. | Fixed and launch-tested locally |
| High | `TerminalLocal.entitlements:7`, `.github/workflows/release.yml:57,124,168,193,218`, `scripts/notarize.sh` | Only ad hoc builds need the library validation exception. With all Apple secrets set, the workflow requires a matching Developer ID Application identity, inside-out signing and notarization of the app and DMG, and rejects the exception in the signed app. With none set, it publishes an ad hoc build that keeps the exception. A partial set fails. | Open for ad hoc releases, including 0.8.0. Developer ID run pending |
| High | `Onboarding/OnboardingUpdateCheck.swift` | Before onboarding, the app accepts only HTTPS feeds and redirects, limits the body to 256 KiB, rejects DTDs, disables external entity loading and displays only bounded numeric versions. | Covered by parser and scheme tests |
| High | `Info.plist:39–43`, `.github/workflows/release.yml:241–257,300`, `scripts/verify-update.swift:14` | The pinned SwiftPM tool receives the base64-filtered Sparkle key on stdin. CryptoKit verifies the stapled DMG against the app's public key before GitHub publication. The existing feed and archive URLs use HTTPS. | Fixed and locally verified with a disposable key including a trailing % |
| High | `.github/workflows/ci.yml:27,41–43`, `.github/workflows/release.yml:27–32,86–99`, `.github/workflows/release-notes.yml:28,36` | CI has read-only contents access and checkout does not persist credentials. Workflows pin actions to commits. Release tags enter shell steps through environment variables and pass format checks. Manual runs produce unsigned test artifacts only. | Fixed, actionlint passed |
| Medium | `scripts/append-appcast-entry.py:36–48,51–69,92–96,108–115` | New entries require HTTPS, a version, a positive build and length, and a 64-byte signature. ElementTree escapes text and attributes. A retry with different archive metadata stops before publication. | Fixed, two Python tests passed |
| Medium | `Resources/default.conf:30–33`, `GhosttyRuntime.swift:174,192,260` | OSC 52 reads default to deny and writes to allow. Libghostty flags unsafe pastes. A focused native sheet handles confirmation, shows a bounded paste preview with escaped controls, cancels on Escape and rejects requests for inactive panes. Bracketed paste keeps Ghostty's normal behavior. Users can override defaults. | Fixed, AppKit sheet cancellation tested |
| Medium | `GhosttyRuntime.swift:111,129,141`, `TerminalContent.swift:5,43` | Command-click handoff accepts HTTP, HTTPS, mail and SSH links. SSH handoff accepts only plain ASCII names, bracketed IPv6 and optional valid ports. Percent escapes are rejected. Other schemes and local paths are ignored. Titles are single-line, bounded and stripped of bidi controls. The app supplies command-finished notification text. Generic terminal notification and window-control actions remain unhandled. | Implemented, URL and title policy unit-tested |
| Medium | `SavedConnections/SavedConnection.swift:109,132,144,165`, `AppDelegate.swift:695`, `TerminalWindowController.swift:102`, `Settings/AppSettings.swift:47` | The editors show inline errors. Both launch paths validate effective credentials and each active ProxyJump hop. Shell quoting preserves spaces and apostrophes in identity paths. Generated theme and font settings stay on one line. | Fixed, unit and SSH compatibility tests passed |
| Medium | `Persistence/PrivateStorage.swift:14,29,48`, `Persistence/AppPersistence.swift:60` | New settings, generated config, workspace, connection, backup and layout files use private atomic replacement. Directories use 0700 and new files use 0600. Existing files are tightened on access where possible. Reading through a symlink leaves the target mode intact. Deep split layouts fail decoding. | Fixed for these stores, tested with migration and malformed data |
| Medium | `Resources/gastty-ssh:81,153,181–196`, `scripts/adapt-ssh.py:36` | The probe selects one of two local TERM values with local expiry. The server's advertised capability is treated as a hint. The cache accepts only known values and numeric expiry, uses a private directory and replaces entries from a unique temporary file. The shell adapter forwards arguments separately. | Fixed, Docker suite passed |
| Info | `SavedConnections/ConnectionsWindowController.swift:95`, `Persistence/PrivateStorage.swift:14`, `Info.plist:1` | The connection outline accepts internal drags. No file-drop command builder or inbound URL scheme is registered by the terminal app. Workspace directory names use UUIDs. | Recorded |
| Info | `.github/dependabot.yml:4`, `project.yml:23`, `vendor/ghostty` gitlink | Weekly Actions updates already configured. Sparkle is pinned to 2.11.0. Ghostty 1.4.0 is pinned at `83fb95624b0439ee660c2679b43b38c8b63769cd`. | Inventory verified, advisory review deferred |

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

**Signing decision.** The app sandbox remains off to preserve shell and filesystem access. The table above describes ad hoc builds. Without the local exception, dyld reported different Team IDs for the ad hoc host and Sparkle. Signed releases use the same Developer ID for both and keep [hardened runtime](https://developer.apple.com/documentation/security/hardened-runtime) library validation enabled. Local testing found zero valid signing identities. A rehearsal on a disposable app copy signed both XPC services, Autoupdate, Updater.app, Sparkle.framework and Gastty in that order using ad hoc signatures without timestamps. Deep strict verification passed for that earlier build. Both current entitlement files enable `com.apple.security.smartcard` for security keys and keep the sandbox disabled. Only `TerminalLocal.entitlements` disables library validation.

## First Developer ID release

1. Confirm the tag run selects the expected Developer ID Application team and builds arm64 only. Check both Apple submissions for `Accepted` and both `stapler validate` results.
2. Download the final DMG to a clean Mac. Run `codesign --verify --deep --strict` and `xcrun stapler validate` on the DMG and the app copied from it. Check the DMG with `spctl -a -vv -t open --context context:primary-signature` and the app with `spctl -a -vv -t exec`.
3. Inspect the app, Sparkle framework, XPC services, Autoupdate and Updater.app with `codesign -dv --verbose=4`. Confirm the same TeamIdentifier, timestamp and runtime flag on each. Use `codesign -d --entitlements - --xml` on Gastty to confirm the absence of `disable-library-validation` and `get-task-allow`.
4. Launch the installed app on Apple Silicon, verify terminal input and Unicode rendering, then run **Check for Updates** and confirm Sparkle loads the feed. On a disposable previous installation, complete an update from the published appcast, relaunch and verify the installed version and signature.

## Remaining work

- **Credential handling.** `SavedConnections/CredentialStore.swift` reads and writes credential metadata through `PrivateStorage`. Passwords stay in Keychain under the bundle identifier and credential UUID. Adds and password replacements specify `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`. Existing items receive the setting on replacement. The credentials table caches the results of background attribute queries. Terminal launches and key installation share the same exact-account checks and withhold saved passwords on ambiguous or hardware routes. Test the signed app’s Keychain behavior and migration with disposable accounts before release.
- **Dependencies, deferred.** Maintainers should record advisory coverage for the exact upstream revisions before release and repeat the compatibility suite on any dependency change. The local tests cover the Apple Silicon build. Developer ID distribution remains unverified. Intel Macs are not supported.

## Reproducing the checks

Use the matching prebuilt framework, terminfo and shell resources. Run from a logged-in macOS desktop with Docker available.

```sh
xcodegen
swiftlint --quiet Sources/
actionlint
xcodebuild -project Gastty.xcodeproj -scheme Gastty -configuration Debug -derivedDataPath build/ -destination 'platform=macOS' test
scripts/smoke-appkit.sh
scripts/test-ssh-compat/run.sh
python3 scripts/test-appcast.py
xcodebuild -project Gastty.xcodeproj -scheme Gastty -configuration Release -derivedDataPath build/ -destination 'platform=macOS' ONLY_ACTIVE_ARCH=YES build
codesign --verify --deep --strict build/Build/Products/Release/Gastty.app
codesign -d --entitlements - --xml build/Build/Products/Release/Gastty.app
```

The original audit run passed 37 XCTest cases, the AppKit smoke suite including terminal key echo, Escape cancellation and editor retries, 72 Docker SSH checks and two appcast tests. Two key-only logins to a separate test server reported `xterm-ghostty`. The second reused the unchanged 0600 cache file under a 0700 directory without a second setup probe. The hardened ad hoc Release rendered ASCII and Unicode. Actionlint and ShellCheck passed. Local fixtures confirmed all seven missing-secret failures and distinct manual artifact names. The Docker suite removed its per-run images, containers, network and temporary directory. Debug had no new build warnings. Release retained two pre-existing Ghostty ImGui debug-symbol warnings. The local AppKit harness emitted a nonfatal sandbox-extension diagnostic while running its temporary app. SwiftLint reported the same 39 warnings as the baseline.
