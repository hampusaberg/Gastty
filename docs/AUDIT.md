# Gastty audit follow-up · 2026-12-21

The December 16 audit started at `b438cee`. The table tracks remaining verification and the December 21 upkeep pass. Earlier fixes are in the commit history. Paths are relative to `Sources/TerminalApp/` unless they start at the repository root.

| Item | Location | Implementation | Remaining checks |
|---|---|---|---|
| H2 Implemented, GUI verification pending | Persistence/JSONFile.swift, Persistence/PrivateStorage.swift, Workspaces/WorkspaceStore.swift, SavedConnections/CredentialStore.swift | Coordinate saves across instances, protect damaged or newer data, preserve symlink targets and report failed writes. Journal imports and removals. Roll back credential failures and skip onboarding during recovery. | Temporary-directory tests cover concurrent edits, recovery retention, permissions, failed writes and interrupted deletion. Keychain ordering uses mocks. Verify the panel and side-by-side builds in an isolated profile. |
| H4 Complete checking enabled | project.yml, GhosttyRuntime.swift, SavedConnections, SecurityKeys, Persistence | Swift 6.3.3 in Swift 5 language mode reported 97 distinct warnings at `21646ba` and zero after isolation and sendability changes. Counts include app, helper and tests, deduplicated by file, line, column and message from clean Debug builds with `SWIFT_STRICT_CONCURRENCY=complete`. | macOS 13 remains the app minimum. Verify clipboard callbacks, prompt cancellation and window teardown on a live Mac. Swift 6 language mode remains a separate migration. |
| H5 Done | project.yml, .github/workflows | The app and signing tool share the checksum-verified [Sparkle 2.11.0](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0) SwiftPM artifact. Pinned [checkout 7.0.1](https://github.com/actions/checkout/releases/tag/v7.0.1) and [cache 6.1.0](https://github.com/actions/cache/releases/tag/v6.1.0). | Local workflow lint and disposable signature and feed checks passed. First hosted run with recursive checkout and cache restore, and a signed upgrade from 0.8.3, remain pending. |

## Callback and storage boundaries

- The main actor owns app-wide stores, prompt presentation and AppKit teardown. The Ghostty wakeup callback coalesces ticks from any thread. Synchronous config and clipboard callbacks use borrowed C data before returning. Queued confirmations retain the surface host through completion, including denial after a config reload.
- The askpass socket worker and SFTP transfer each wait on a one-shot semaphore. Only the main actor finishes a reply. The worker reads it after a successful wait. The PIV listener uses a serial dispatch queue for clients and locks for shared state. Card work stays off the main actor.
- Each credential store allows one save at a time. After initial loading, a serial metadata queue handles file reads, writes and rollback under a separate credential file lock. The store checks file protection before starting a save. Keychain calls use their own serial queue. Tests use mock Keychain operations and temporary directories.
- The release job runs `sign_update -f - -p` from the app’s SwiftPM artifact. It verifies the signature, adds the archive length and passes the two attributes to `append-appcast-entry.py`. It does not consume output from `generate_appcast`.

## Hosted runners

Both Actions use Node 24. The hosted jobs use neither `pull_request_target` nor `workflow_run`, so the new [checkout restrictions](https://github.com/actions/checkout/releases/tag/v7.0.0) require no opt-in. Recursive checkout, credential persistence and cache keys remain unchanged. CI disables credential persistence. The two publishing jobs keep it for their existing pushes.

## Verification

Run the [headless checks](../CONTRIBUTING.md#headless-checks) on Apple Silicon. The test target requires macOS 14 or later. The app and helper target macOS 13. The [release checklist](SECURITY-AUDIT.md#first-developer-id-release) covers distribution signing and notarization.

Use a disposable macOS profile to verify first launch and notification consent, keyboard layouts and [text input](APPEARANCE.md#text-input-and-clipboard), mixed-DPI resizing, sleep and wake, overlapping tab drags, workspace switching and last-window quit. Exercise [SSH prompts](SSH.md#credentials-and-prompts) with a disposable login and temporary keychain. Check recovery after a failed write and a conflicting workspace deletion in a second copy. Pending edits can be lost if the final write at quit fails.

## Historical measurements

* On arm64, Xcode 26.6, Swift 6.3.3, `scripts/benchmark-connections.sh dbd136c`
  and `scripts/benchmark-connections.sh` used -O and timed 21 warm filters
  per synthetic workspace in reverse reference order. Median milliseconds before
  → after were 0.189 → 0.112 at 100 records, 15.473 → 0.845 at 1,000 and
  380.629 → 3.058 at 5,000. The benchmark excludes decoding, first index
  construction and table rendering. The index adds O(n) storage.
* A Debug AppKit harness compared the first leaf’s superview before and after
  each of 100 calls to `activateTab(at: 0)` on a two-pane active tab. Keeping
  the container attached reduced view replacements from 100 to zero.
