# Terminal benchmarks

This historical baseline predates the idle rendering fix and the upgrade to Ghostty 1.4.0. See [Gastty performance](PERFORMANCE.md) for measurements after both changes.

With **ten separate processes**, Gastty used 8.83% of one core and Ghostty used 1.33% at the same 111 × 31 grid. With one process they used 1.05% and 1.18%. These results prompted an investigation into idle work when windows overlap.

## Release baseline

17 December 2026 · Apple M5 · 16 GiB · macOS 27.2 (26B123) · AC power. Gastty 0.7.10 (20) was built in Release from local `main` snapshot `cff7ae9` in the benchmark worktree. That revision pins Ghostty at `19e20f7`. The exact source revision of the existing local GhosttyKit framework was not independently verified.

Each value is the median of three trials after one warm-up per app. The machine was in normal use. Window sizes and grids were stable across launches, including all ten-process samples. Gastty and Ghostty both received `window-width = 111` and `window-height = 31` in private XDG configs. Gastty creates a 900 × 600 point window in AppKit. Terminal and cmux used their own profiles and saved geometry. Scrollback limits and fonts were left at each app's settings. The numbers include any differences in those settings.

### Launch, output and latency

| App | Window pt | Grid | Window ms | Prompt ms | 100 MiB cat s | 1M seq s | FIFO → pixel ms |
|---|---:|---:|---:|---:|---:|---:|---:|
| Gastty 0.7.10 | 900 × 600 | 111 × 31 | 222 | 228 | 1.041 | 1.047 | 29.6 |
| Ghostty 1.3.1 | 896 × 567 | 111 × 31 | 240 | 209 | 0.971 | 1.057 | 28.9 |
| Terminal 2.15 | 860 × 499 | 120 × 30 | 200 | 200 | 2.656 | 1.016 | 56.5 |
| cmux 0.65.2 | 1800 × 1051 | 194 × 58 | 812 | 1,160 | 0.392 | 1.239 | 31.3 |

Output times include a device status reply after the final byte. These observations replace the earlier producer-exit timings. A terminal can acknowledge the query before the final frame reaches the display. cmux also had a larger grid, so its file time alone cannot establish rendering speed.

### After one million numbered lines

| App | Physical after MiB | Δ physical MiB | RSS after MiB | Δ RSS MiB |
|---|---:|---:|---:|---:|
| Gastty 0.7.10 | 177.8 | 8.9 | 176.3 | 8.9 |
| Ghostty 1.3.1 | 118.1 | 9.0 | 102.1 | 8.9 |
| Terminal 2.15 | 58.5 | 17.7 | 76.7 | 16.6 |
| cmux 0.65.2 | 252.7 | 2.5 | 150.2 | 11.7 |

Each delta uses a before and after pair from the same trial. Gastty's post-flood physical footprint varied by less than 1 MiB across trials while its RSS varied by 85 MiB. The terminal may retain only a fraction of the output.

### Idle with one process

| App | Physical MiB | RSS MiB | CPU % | Interrupt wakeups/s | Package idle wakeups/s | Threads |
|---|---:|---:|---:|---:|---:|---:|
| Gastty 0.7.10 | 168.8 | 177.1 | 1.045 | 139.1 | 58.6 | 12 |
| Ghostty 1.3.1 | 109.1 | 106.7 | 1.175 | 147.6 | 13.7 | 13 |
| Terminal 2.15 | 40.8 | 58.8 | 0.045 | 1.3 | 0.0 | 9 |
| cmux 0.65.2 | 250.2 | 187.5 | 2.115 | 156.0 | 0.9 | 17 |

### Idle with ten separate processes

| App | Physical MiB | RSS MiB | CPU % | Interrupt wakeups/s | Package idle wakeups/s | Threads |
|---|---:|---:|---:|---:|---:|---:|
| Gastty 0.7.10 | 1,689.7 | 1,319.2 | 8.828 | 1,485.5 | 441.6 | 121 |
| Ghostty 1.3.1 | 693.4 | 1,018.7 | 1.326 | 152.3 | 7.2 | 103 |
| Terminal 2.15 | 462.0 | 641.8 | 1.384 | 11.9 | 0.0 | 88 |

This Mac allowed window capture and denied synthetic key events. The latency column therefore measures FIFO request to observed color change. Key-to-pixel and ⌘T remain unverified. cmux is single-instance, so only its one-process results are available. Warp and Wave were already running and were skipped to preserve their sessions. iTerm2 was absent.

<details>
<summary>p90 / sample standard deviation in the same units</summary>

| Metric | Gastty | Ghostty | Terminal | cmux |
|---|---:|---:|---:|---:|
| `window_ms` | 236.782 / 8.821 | 484.295 / 143.927 | 201.974 / 2.200 | 1074.537 / 160.831 |
| `prompt_ms` | 236.903 / 7.225 | 416.828 / 123.877 | 202.054 / 2.202 | 1361.039 / 123.115 |
| `one_rss_MiB` | 177.391 / 50.329 | 118.359 / 13.761 | 64.656 / 8.833 | 223.703 / 45.366 |
| `one_physical_MiB` | 169.079 / 0.219 | 109.173 / 0.074 | 40.907 / 0.135 | 250.626 / 0.512 |
| `one_threads` | 12.000 / 0.000 | 13.000 / 0.577 | 9.000 / 0.000 | 18.000 / 0.577 |
| `one_cpu_pct` | 1.065 / 0.074 | 1.190 / 0.172 | 0.070 / 0.019 | 2.207 / 0.212 |
| `one_interrupt_wakeups_s` | 140.619 / 1.637 | 155.850 / 8.081 | 1.299 / 0.115 | 171.354 / 9.592 |
| `one_pkg_idle_wakeups_s` | 79.949 / 14.585 | 18.783 / 9.269 | 0.100 / 0.058 | 3.298 / 1.664 |
| `seq_s` | 1.081 / 0.020 | 1.069 / 0.013 | 1.040 / 0.014 | 1.295 / 0.060 |
| `after_1M_rss_MiB` | 186.250 / 46.569 | 127.250 / 17.367 | 81.266 / 11.196 | 239.047 / 52.768 |
| `growth_rss_MiB` | 11.000 / 6.294 | 11.203 / 13.212 | 17.875 / 2.726 | 51.578 / 63.846 |
| `after_1M_physical_MiB` | 177.970 / 0.243 | 118.157 / 0.039 | 58.532 / 0.641 | 253.579 / 1.067 |
| `growth_physical_MiB` | 8.922 / 0.039 | 9.125 / 0.111 | 17.828 / 0.746 | 2.953 / 0.556 |
| `cat_s` | 1.043 / 0.002 | 0.972 / 0.009 | 2.673 / 0.011 | 0.416 / 0.014 |
| `fifo_pixel_ms` | 29.650 / 0.497 | 29.622 / 1.036 | 59.661 / 1.964 | 34.888 / 2.080 |
| `procs10_rss_MiB` | 1386.828 / 289.419 | 1050.297 / 162.130 | 645.297 / 2.034 | — |
| `procs10_physical_MiB` | 1694.729 / 2.914 | 693.526 / 0.561 | 469.382 / 6.761 | — |
| `procs10_threads` | 126.000 / 3.606 | 107.000 / 2.646 | 89.000 / 1.000 | — |
| `procs10_cpu_pct` | 9.572 / 0.444 | 1.424 / 0.130 | 1.435 / 0.134 | — |
| `procs10_interrupt_wakeups_s` | 1498.120 / 55.344 | 163.939 / 8.638 | 11.897 / 0.233 | — |
| `procs10_pkg_idle_wakeups_s` | 476.384 / 211.486 | 28.689 / 14.610 | 0.599 / 0.346 | — |

</details>

Nearest-rank p90 is the maximum at n = 3. Standard deviation uses the sample formula at n ≥ 2 and is recorded as zero for a single observation. Ghostty took 484 ms to show a window in one trial, twice its median. Repeat with at least ten trials before acting on small differences.

Raw reports cover [Gastty and Ghostty](benchmarks/2026-12-17-pair.json), [the remaining installed presets](benchmarks/2026-12-17-others.json) and a [separate single-trial Gastty check](benchmarks/2026-12-17-recheck.json). The check is excluded from all tables. The checkout root is replaced by `$REPO`.

## What to profile first

1. **Idle work in overlapping windows.** Gastty's median interrupt rate rose from 139 to 1,485/s across ten processes. Ghostty went from 148 to 152/s. Even the lowest ten-process CPU result for Gastty (8.78%) exceeded the highest for Ghostty (1.42%). [TerminalWindowController](../Sources/TerminalApp/TerminalWindowController.swift) reasserts focus on key-window changes and [SurfaceHostView](../Sources/TerminalApp/SurfaceHostView.swift) clears focus on responder changes. A covered window can retain its first responder. Trace cursor blinking, timers and render callbacks by occlusion state, then test forwarding visibility changes to libghostty.
2. **Per-process graphics memory.** The median physical footprint gap was 60 MiB with one process and 996 MiB with ten. The million-line workload added about 9 MiB in both apps. Start with retained drawables, IOSurfaces and layer-backed chrome in idle windows. [SurfaceHostView](../Sources/TerminalApp/SurfaceHostView.swift) creates a non-opaque Metal layer sized in backing pixels. Compare visible and covered windows, then repeat with tabs to separate process overhead from surface costs.
3. **Mixed output.** At the same grid, Gastty took 1.041 s for the 100 MiB file and Ghostty took 0.971 s, a 7% gap. Their numbered-line times differed by only 1%, and those include number formatting. [GhosttyRuntime](../Sources/TerminalApp/GhosttyRuntime.swift) queues a main-thread tick for each wakeup. Count ticks and profile glyph fallback with separate ASCII, UTF-8 and ANSI payloads at the same font and size.

These are profiling hypotheses. The benchmark cannot establish causation or isolate the cost of ten tabs.

## Reproduce

Use an unlocked Mac with the macOS 14+ SDK, Xcode command line tools, system Python 3 and a zsh login shell. Prepare the framework and resources as in [Contributing](../CONTRIBUTING.md). From the repository root run

```sh
xcodegen
xcodebuild -project Gastty.xcodeproj -scheme Gastty -configuration Release \
  -derivedDataPath build/ -destination 'platform=macOS' ONLY_ACTIVE_ARCH=YES build
scripts/bench/run.sh
```

The default runs all six metric groups three times for Gastty alone, roughly two minutes here. The runner compiles a small Objective-C probe into its temporary directory. It needs no package installs, sudo, application instrumentation or app source. It writes raw trials, warm-up, versions, errors, machine details and per-metric statistics to `build/bench/<timestamp>/results.json` and a table to `results.md`. Use a fresh `--out` directory to keep each result.

```sh
scripts/bench/run.sh --app gastty,ghostty --layout windows --runs 3 --out build/bench/pair
scripts/bench/run.sh --app terminal,warp,cmux,wave --layout windows --runs 3 --out build/bench/others
scripts/bench/run.sh --app gastty --metrics launch,throughput,idle --runs 1 --out build/bench/recheck
scripts/bench/run.sh --app gastty,ghostty --metrics launch,throughput --runs 10
scripts/bench/run.sh --app terminal --metrics idle,ten --layout tabs
scripts/bench/run.sh --bundle-id com.mitchellh.ghostty --metrics launch
/usr/bin/python3 -B scripts/bench/test_bench.py
```

The runner warms each app once, even when launch timing is omitted. Use `--no-warmup` to skip this step. Set `--settle` in seconds to change the default five-second pause after launch, after opening the last session and after the scrollback flood.

Presets are `gastty` (the Release product), `ghostty`, `iterm2`, `terminal`, `warp`, `cmux` and `wave`. `all` selects only existing presets under /Applications, Apple's system Terminal and the local Release product. Bundle ID alone uses Launch Services. Give a path as well to select an exact build, especially when two apps share an ID.

### Comparing a future Rust build

Package it as a normal macOS .app with a bundle ID and executable. No benchmark API is required. Launching the executable must bring up one interactive zsh inheriting ZDOTDIR for the shell metrics. A build that ignores the environment can still provide window time. Setup in [presets.py](../scripts/bench/presets.py) is keyed by bundle ID. Give a new build a distinct ID to avoid the Gastty settings seed. Run both builds with the same power source, display, window dimensions, scrollback policy, permissions, metric set and layout. Reverse order on a second pass and keep the original reports.

```sh
scripts/bench/run.sh --app gastty --runs 10 --layout windows --out build/swift
scripts/bench/run.sh --app /path/to/GasttyRust.app --bundle-id org.example.GasttyRust \
  --runs 10 --layout windows --out build/rust
```

### Isolation and cleanup

Run from a different host app. The runner skips running bundle IDs to avoid single-instance handoff. It launches each executable directly, targets that PID for key events and window capture, and never quits by app name. On completion, errors, Ctrl-C or SIGTERM, it snapshots descendants while its own GUI children are still alive, then terminates and waits for those children. It follows the process tree through inaccessible intermediates such as setuid `login`. A descendant must have a verified parent, the current UID and a start time at or after the launch. The runner rechecks its identity before signaling a leftover helper. SIGKILL and system crashes cannot be handled.

Each launch gets a private working directory, HOME, CFFIXED_USER_HOME, XDG_CONFIG_HOME, TMPDIR, ZDOTDIR and zsh startup files. Gastty gets `hasCompletedOnboarding` in temporary Application Support. Wave gets a private Electron data path. The harness never writes to the user's preferences or dotfiles. macOS preference services can still supply saved frames and profiles, and the apps themselves can update normal launch metadata. Use a disposable macOS account if that matters. A restored session, custom command or first-run dialog may prevent the shell marker from appearing.

## What each sample measures

- **Launch** starts just before spawning the executable. Every 5 ms plus query time, Core Graphics looks for that PID's first on-screen layer-zero window with positive alpha and at least 160 × 100 points. A splash screen can qualify. Separately, zsh publishes a PID-specific `precmd` marker before the first prompt. This can precede window visibility. Neither proves a glyph reached the display. Caches are never flushed.
- **Geometry** comes from `CGWindowBounds` in points and a FIFO request for the live zsh `COLUMNS` and `LINES` after settling. When sampling idle work the runner waits until the sample ends so the request cannot disturb it. It records each GUI process in the ten-process test. In tabs mode it measures the window and primary shell only.
- **Idle** uses a 10 s delta of user and system CPU time, interrupt wakeups and package idle wakeups via `proc_pid_rusage`. CPU uses Mach timebase conversion, with 100% meaning one core. Package idle wakeups depend on system-wide activity and can fall to zero. Physical footprint, RSS and `proc_pidinfo` thread count are sampled at the end. Only GUI processes count. This excludes shells, helpers and WindowServer, so apps with separate renderers can be undercounted.
- **Ten sessions** start clean. With key-posting access, `auto` waits 300 ms, sends PID-directed ⌘T and checks for a new prompt marker on each step. This assumes a US keyboard mapping and the standard new-tab shortcut. The markers prove shell starts, but cannot verify UI layout. Without permission, `auto` launches ten independent GUI processes and sums counters. Use `--layout windows` to force this test. Overlap, focus and per-process overhead all affect the result. Single-instance apps may require `--layout tabs`.
- **Throughput** starts Python's monotonic clock immediately before sending a FIFO command to zsh. The shell runs `/usr/bin/seq -f '%.0f' 1 1000000` or `/bin/cat` on a deterministic 100 MiB file containing ASCII, UTF-8 and ANSI color. After each payload zsh saves the tty settings, switches to raw mode without echo, sends DSR `ESC [ 5 n` and reads `ESC [ 0 n` from `/dev/tty` with a five-second timeout per read. It restores the tty and atomically renames a marker containing both exit codes. The clock stops when Python sees the marker, polling at 1 ms intervals. Missing or invalid replies and producer errors invalidate the sample. This includes formatting, PTY backpressure, terminal query handling and marker overhead. A reply confirms the query was processed. Drawing and presentation can continue afterward.
- **Scrollback** samples GUI physical footprint (`ri_phys_footprint`) and RSS immediately before the sequence flood and again after its reply and settling delay, before the mixed file. Growth is the paired difference per trial. Terminals can discard old lines and RSS can fall under memory pressure.
- **Experimental latency** requires macOS 14+ and existing Screen Recording permission. ScreenCaptureKit observes the target window only. Once the center is red, a PID-directed CGEvent for X triggers a zsh widget that turns the background blue. The stopwatch ends when the center 8 × 8 pixels of a 64 × 64 capture turn blue. No images are saved. Without event access, a FIFO triggers the same output and the metric is labeled `fifo_pixel_ms`. Only `key_pixel_ms` includes keyboard event delivery. Both include shell work, compositor timing, screenshot overhead and polling. Neither measures physical keypress to display scanout.
