# Terminal benchmarks

On this M5, the clearest difference was idle work with **ten separate windows**. Gastty averaged 6.63% of a core in the median trial, compared with Ghostty at 1.35% and Terminal at 0.20%. With one window, Gastty and Ghostty were much closer. Gastty finished the 100 MiB file in 1.08 s, compared with 0.95 s for Ghostty and 2.73 s for Terminal.

## First baseline

17 December 2026 · Apple M5 · 16 GiB · macOS 27.2 (26B123) · AC power. Gastty 0.7.10 (20), Release from `43ae772`, with the existing local GhosttyKit framework. The checkout pinned Ghostty at `19e20f7`. The copied framework's exact source revision was not independently verified.

Each cell is the median of three fresh launches after one warm-up. Times are warm-cache observations. The machine was in normal use and app defaults, including window size and scrollback limits, differed. This is a starting point for repeat testing.

### Launch, output and scrollback

| App | Window ms | Prompt ms | 100 MiB cat s | 1M seq s | RSS after MiB | Δ RSS MiB | FIFO → pixel ms |
|---|---:|---:|---:|---:|---:|---:|---:|
| Gastty 0.7.10 | 235 | 254 | 1.081 | 1.060 | 122.9 | 9.7 | 29 |
| Ghostty 1.3.1 | 262 | 215 | 0.946 | 1.043 | 120.0 | 10.2 | 33 |
| Terminal 2.15 | 213 | 213 | 2.729 | 0.964 | 73.2 | 16.3 | 69 |
| cmux 0.65.2 | 715 | 1,081 | 0.371 | 1.184 | 254.2 | 49.9 | 34 |
| Wave 0.14.5 | 1,006 | — | — | — | — | — | — |

### One window and one tab

| App | RSS MiB | Physical MiB | CPU % | Idle wakeups/s | Threads |
|---|---:|---:|---:|---:|---:|
| Gastty 0.7.10 | 113.2 | 169.2 | 0.750 | 44.376 | 13 |
| Ghostty 1.3.1 | 109.7 | 157.7 | 0.966 | 74.865 | 13 |
| Terminal 2.15 | 54.0 | 42.2 | 0.041 | 0.300 | 8 |
| cmux 0.65.2 | 204.3 | 252.3 | 2.767 | 26.095 | 18 |

### Ten windows, each in a separate process

| App | RSS MiB | Physical MiB | CPU % | Idle wakeups/s | Threads |
|---|---:|---:|---:|---:|---:|
| Gastty 0.7.10 | 963.8 | 1,693.3 | 6.635 | 317.544 | 124 |
| Ghostty 1.3.1 | 1,052.0 | 1,141.1 | 1.350 | 58.669 | 110 |
| Terminal 2.15 | 587.4 | 409.9 | 0.198 | 3.197 | 89 |

This Mac allowed window capture and denied synthetic key events. The ten-session fallback therefore uses separate windows. The latency column measures a FIFO request through observable screen change. Key-to-pixel timing and the ⌘T path remain unverified here.

Warp 0.2026.12.09.08.19.01 was already running and was skipped to protect the open session. iTerm2 was absent. Wave showed a window but never produced the isolated shell marker within six seconds. cmux exited on a second launch in a preliminary test, so the runner skips its ten-process test. Missing signals have no samples.

<details>
<summary>p90 / population standard deviation in the same units</summary>

| Metric | Gastty | Ghostty | Terminal | cmux | Wave |
|---|---:|---:|---:|---:|---:|
| `window_ms` | 583.109 / 166.768 | 341.119 / 44.334 | 224.610 / 12.019 | 753.735 / 29.966 | 1047.488 / 22.158 |
| `prompt_ms` | 589.701 / 164.436 | 316.615 / 55.023 | 224.827 / 18.053 | 1090.124 / 4.121 | — |
| `one_rss_MiB` | 125.031 / 44.512 | 120.906 / 9.198 | 64.750 / 7.256 | 207.156 / 3.772 | — |
| `one_physical_MiB` | 170.298 / 0.782 | 157.845 / 0.234 | 42.329 / 0.746 | 252.751 / 1.211 | — |
| `one_threads` | 13.000 / 0.471 | 13.000 / 0.471 | 9.000 / 0.471 | 18.000 / 0.000 | — |
| `one_cpu_pct` | 0.861 / 0.192 | 1.184 / 0.272 | 0.043 / 0.003 | 2.771 / 0.083 | — |
| `one_idle_wakeups_s` | 52.776 / 23.154 | 77.124 / 25.051 | 0.400 / 0.082 | 66.032 / 22.590 | — |
| `seq_s` | 1.110 / 0.029 | 1.069 / 0.014 | 0.991 / 0.044 | 1.190 / 0.003 | — |
| `after_1M_MiB` | 134.719 / 44.890 | 129.359 / 6.536 | 81.062 / 9.719 | 255.906 / 3.316 | — |
| `growth_MiB` | 9.688 / 0.379 | 15.062 / 2.792 | 19.250 / 3.615 | 50.062 / 0.585 | — |
| `cat_s` | 1.295 / 0.108 | 0.957 / 0.007 | 3.137 / 0.219 | 0.390 / 0.011 | — |
| `fifo_pixel_ms` | 32.949 / 2.427 | 35.414 / 1.747 | 71.803 / 3.547 | 35.413 / 1.729 | — |
| `windows10_rss_MiB` | 1012.891 / 328.868 | 1060.859 / 54.854 | 597.516 / 21.484 | — | — |
| `windows10_physical_MiB` | 1697.511 / 2.774 | 1142.464 / 0.715 | 410.335 / 1.139 | — | — |
| `windows10_threads` | 125.000 / 2.625 | 111.000 / 1.700 | 90.000 / 1.247 | — | — |
| `windows10_cpu_pct` | 7.170 / 0.753 | 1.529 / 0.203 | 0.379 / 0.092 | — | — |
| `windows10_idle_wakeups_s` | 417.871 / 63.184 | 67.332 / 4.471 | 5.896 / 2.410 | — | — |

</details>

The p90 uses nearest rank and is the maximum at n = 3. One Gastty launch took 583 ms to show a window, against 224 and 235 ms for the other two. One-window RSS ranged from 25 to 125 MiB, while physical footprint stayed within 2 MiB. System activity, including unrelated disk work during the first pass, makes CPU, wakeups, launch and RSS particularly noisy. Repeat with at least ten trials before acting on small differences.

Raw reports cover [Gastty and Ghostty](benchmarks/2026-12-17-pair.json), [the remaining presets](benchmarks/2026-12-17-others.json) and a [separate single-trial Gastty verification](benchmarks/2026-12-17-recheck.json). The checkout root is replaced by `$REPO`. The verification reproduced 1,692 MiB and 7.86% CPU with ten processes. It is excluded from the three-trial summaries.

## What to profile first

1. **Idle work in covered windows.** With ten processes, Gastty used 4.9× Ghostty's CPU and generated 318 vs 59 package idle wakeups/s. [TerminalWindowController](../Sources/TerminalApp/TerminalWindowController.swift) reasserts focus when a window becomes key. [SurfaceHostView](../Sources/TerminalApp/SurfaceHostView.swift) clears it on responder changes. A covered window can keep its first responder. Gastty never forwards window occlusion to libghostty, whereas the vendored Ghostty controller calls `ghostty_surface_set_occlusion`. Check cursor blink and render activity in a covered window before attributing the difference to tab count.
2. **Per-window physical footprint.** Gastty used 169 vs 158 MiB for Ghostty and 42 MiB for Terminal. With ten processes the gap to Ghostty reached 552 MiB. [SurfaceHostView](../Sources/TerminalApp/SurfaceHostView.swift) creates a non-opaque CAMetalLayer and sets its drawable size in backing pixels. [TerminalWindowController](../Sources/TerminalApp/TerminalWindowController.swift) also builds layer-backed chrome and hidden controls up front. Compare retained Metal drawables and IOSurfaces at matched pixel sizes, then separate fixed per-process costs from window costs with the tab test.
3. **Mixed output.** Gastty took 14% longer than Ghostty to write the mixed file and 2.9× as long as cmux. For plain numbered lines the Ghostty gap was only 2%. [GhosttyRuntime](../Sources/TerminalApp/GhosttyRuntime.swift) queues a main-thread tick per wakeup, while [SettingsStore](../Sources/TerminalApp/Settings/SettingsStore.swift) generates app-specific font and theme settings. Check tick frequency, fallback glyph rasterization and line wrapping with matched grids and fonts. The marker can favor deeper buffering, so compare screen catch-up before concluding that cmux renders faster.

These are hypotheses. No application code was changed. The 39 ms median prompt gap to Ghostty also warrants a larger sample before profiling the synchronous store and runtime initialization in [AppDelegate](../Sources/TerminalApp/AppDelegate.swift).

## Reproduce

Use an unlocked Mac with the macOS 14+ SDK, Xcode command line tools, system Python 3 and a zsh login shell. Prepare the framework and resources as in [Contributing](../CONTRIBUTING.md). From the repository root run

```sh
xcodegen
xcodebuild -project Gastty.xcodeproj -scheme Gastty -configuration Release \
  -derivedDataPath build/ -destination 'platform=macOS' ONLY_ACTIVE_ARCH=YES build
scripts/bench/run.sh
```

The default runs all six metric groups three times for Gastty alone, about two minutes here. The runner compiles a small Objective-C probe into its temporary directory. It needs no package installs, sudo, application instrumentation or app source. It writes raw trials, warm-up, versions, errors, machine details and per-metric statistics to `build/bench/<timestamp>/results.json` and a table to `results.md`. Use a fresh `--out` directory to keep each result.

```sh
scripts/bench/run.sh --app all --runs 3 --layout windows --out build/comparison
scripts/bench/run.sh --app gastty,ghostty --metrics launch,throughput --runs 10
scripts/bench/run.sh --app terminal --metrics idle,ten --layout tabs
scripts/bench/run.sh --bundle-id com.mitchellh.ghostty --metrics launch
/usr/bin/python3 -B scripts/bench/test_bench.py
```

Presets are `gastty` (the Release product), `ghostty`, `iterm2`, `terminal`, `warp`, `cmux` and `wave`. `all` selects only existing presets under /Applications, Apple's system Terminal and the local Release product. Bundle ID alone uses Launch Services. Give a path as well to select an exact build, especially when two apps share an ID.

### Comparing a future Rust build

Package it as a normal macOS .app with a bundle ID and executable. No benchmark API is required. Launching the executable must bring up one interactive zsh inheriting ZDOTDIR for the shell metrics. A build that ignores the environment can still provide window time. Run both builds with the same power source, display, window dimensions, scrollback policy, permissions, metric set and layout. Reverse order on a second pass and keep the original reports.

```sh
scripts/bench/run.sh --app gastty --runs 10 --layout windows --out build/swift
scripts/bench/run.sh --app /path/to/GasttyRust.app --bundle-id org.example.GasttyRust \
  --runs 10 --layout windows --out build/rust
```

### Isolation and cleanup

The runner skips already-running bundle IDs to avoid redirecting a request into an existing session. Run it from a different host app. It spawns the exact executable directly, targets only that PID for keys and window capture, and never uses app-wide quit or kill-by-name. On completion, errors, Ctrl-C or SIGTERM, it terminates and waits for its own children. It tracks descendants before closing the GUI and checks process birth times before signaling leftover helpers. SIGKILL and system crashes cannot be handled.

Each launch gets a private working directory, HOME, CFFIXED_USER_HOME, XDG_CONFIG_HOME, ZDOTDIR and zsh startup files. The Gastty preset seeds only `hasCompletedOnboarding` in temporary Application Support. Wave gets a private Electron data path. The harness does not edit existing dotfiles, call `defaults write`, change permissions or install profiles. Temporary home variables do not virtualize macOS preferences services. During this run Terminal updated its last-start timestamp and cmux updated internal handle counters, launch identity and updater time in their own preferences domains. Gastty and Ghostty preference files were unchanged. Use a disposable macOS account when even normal app launch metadata must remain isolated. Apps with custom startup commands, restored sessions or first-run screens may need a temporary configuration or may only report a window time.

## What each sample measures

- **Launch** starts just before spawning the executable. Every ~5 ms plus query time, Core Graphics looks for the PID's first on-screen layer-zero window with positive alpha and at least 160 × 100 points. This works without Accessibility or window titles. A splash screen can qualify. Separately, a temporary zsh `precmd` hook writes a PID-specific marker just before the first prompt. This can precede window visibility. Neither signal proves a glyph reached the display. The first launch is retained separately, caches are never flushed and there is no cold-start claim.
- **Idle** allows 2 s to settle, then takes a 10 s delta of process user + system CPU time and package idle wakeups via `proc_pid_rusage`. CPU uses Mach timebase conversion, with 100% meaning one core. Package idle wakeups depend on other system activity and can be zero. RSS, physical footprint and `proc_pidinfo` thread count are sampled at the end. Counts cover only GUI PIDs, excluding shell, helpers and WindowServer. Multi-process renderers can be undercounted.
- **Ten sessions** start clean. With key-posting access, `auto` sends PID-directed ⌘T and checks for a new prompt marker on each step. This assumes a US keyboard mapping and the app's standard new-tab shortcut. The markers prove shell starts, not UI layout. Without permission, `auto` uses ten independent GUI processes and sums counters. Use `--layout windows` to force the same test across hosts. A single-instance terminal may require tabs. Overlapping windows, focus and per-process overhead make this a different workload from tabs.
- **Throughput** uses a private FIFO monitored by zsh's line editor. The shell times `/usr/bin/seq -f '%.0f' 1 1000000` and then `/bin/cat` of a deterministic 100 MiB file containing ASCII, UTF-8 and ANSI color. It writes exit status and elapsed time to a marker after each command. This includes producer cost and PTY backpressure. Final rendering may continue afterward. The zsh clock is wall time, so avoid clock adjustments.
- **Scrollback** samples GUI RSS just before the sequence flood and again 2 s after it, before the mixed file. Growth is the paired difference per trial. Terminals may discard old lines. RSS can drop under memory pressure and is particularly noisy with ten processes. Physical footprint is the more stable idle comparison.
- **Experimental latency** requires macOS 14+ and existing Screen Recording permission. ScreenCaptureKit observes the target window only. Once the center is red, a PID-directed CGEvent for X triggers a zsh widget that turns the background blue. The stopwatch ends when the center 8 × 8 pixels of a 64 × 64 capture turn blue. No images are saved. Without event access, a FIFO triggers the same output and the metric is labeled `fifo_pixel_ms`. Only `key_pixel_ms` includes keyboard event delivery. Both include shell work, compositor timing, screenshot overhead and polling. Neither measures physical keypress to display scanout.
