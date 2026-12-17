# Gastty performance

## Ghostty 1.4.0 evaluation, 17 December 2026

**Adopted.** Ghostty 1.4.0 reduced idle wakeups by 85–87% and cut the time to process 100 MiB of mixed output by 65%. Printing one million numbered lines took 10.8% longer. A second comparison reproduced that slowdown, including with the old scrollback budget. The slowdown comes from upstream, as described below, and Gastty accepts it for the idle and bulk-output gains.

Both runs used Gastty 0.7.10 (20) in Release on an Apple M5 with 16 GiB, macOS 27.2 (26B123) and AC power. The baseline was `aa044cc` with the local GhosttyKit archive identifying itself as `19e20f766`. The trial used the 1.4.0 tag `83fb95624` built with Zig 0.17.0 for arm64. The table shows medians of three trials per build after one warm-up. All windows measured 900 × 600 pt with a 111 × 31 grid.

| Metric | [Baseline](benchmarks/2026-12-17-ghostty-1.4-before.json) | [Ghostty 1.4.0](benchmarks/2026-12-17-ghostty-1.4-after.json) |
|---|---:|---:|
| First window, ms | 198.9 | 193.3 |
| First prompt, ms | 200.5 | 191.7 |
| One process, physical MiB | 103.6 | 105.2 |
| One process, CPU % | 0.972 | 0.620 |
| One process, interrupt wakeups/s | 151.9 | 19.8 |
| Ten processes, physical MiB | 641.7 | 642.2 |
| Ten processes, CPU % | 1.147 | 0.810 |
| Ten processes, interrupt wakeups/s | 145.1 | 21.1 |
| 100 MiB mixed output, s | 1.056 | 0.365 |
| One million numbered lines, s | 1.056 | 1.169 |
| Physical MiB after one million lines | 112.5 | 106.4 |
| Physical growth, MiB | 9.0 | 1.2 |
| RSS after one million lines, MiB | 110.6 | 162.2 |
| RSS growth, MiB | 8.8 | 48.8 |

The [benchmark harness](BENCHMARKS.md) ran with `--app gastty --metrics launch,idle,ten,throughput,scrollback --layout windows --runs 3`. CPU uses one core as 100%. The ten-process rows sum ten overlapping GUI processes. Output timings include the producer and a terminal status reply. They cannot isolate parser time. Memory growth is the median of paired differences after five seconds of settling. The reports replace the worktree path with `$REPO`.

### Checking the slowdown

Ghostty 1.4.0 increases the default scrollback budget from 10 MB to 50 MB and compresses idle history. The byte limit applies to uncompressed content. RSS varied considerably across trials, while physical footprint after the flood fell by 6.1 MiB.

A [three-run recheck](benchmarks/2026-12-17-ghostty-1.4-recheck.json) measured throughput and scrollback in the following order. The first 1.4.0 build set `scrollback-limit-bytes = 10000000` in the bundled defaults. The other two builds were saved copies from the full comparison.

| Build | One million lines, s | 100 MiB, s | RSS growth, MiB |
|---|---:|---:|---:|
| 1.4.0, 10 MB | 1.179 | 0.366 | 5.0 |
| Baseline, 10 MB | 1.049 | 1.044 | 0.3 |
| 1.4.0, 50 MB | 1.167 | 0.360 | 47.2 |

A [final diagnostic](benchmarks/2026-12-17-ghostty-1.4-no-compression.json) added `scrollback-compression = false` to the harness's private Ghostty config for the 10 MB trial. The median was 1.195 s for one million lines. Neither change resolved the regression.

### Cause

Upstream commit `2f0e6659d` split PTY reading and VT parsing into separate threads. Line-buffered `seq` writes very small batches, so the two threads hand off constantly. Over eight alternating runs the 1.4.0 build took 1.188 s against 1.052 s. Gastty used 3.121 s of CPU against 2.246 s, with 353,902 context switches against 26,042. The parser thread was waiting in 92% of profile samples. Standalone VT parsing of the same stream was faster in 1.4.0, at 27.7 ms against 54.1 ms. A private diagnostic build that restored serial PTY reading brought `seq` back to 1.074 s but made 100 MiB of output 28% slower. No configuration setting removed the slowdown. Gastty's tick rate stayed at about 118 Hz, and scrollback compression never ran during the flood.

## Idle windows and output, 17 December 2026

Medians of three Release trials after one warm-up per build on an Apple M5 with 16 GiB, macOS 27.2 and AC power. Both builds used the same local GhosttyKit framework. The source tree pins Ghostty at `19e20f766`.

| Metric | [Main 1490fd2](benchmarks/2026-12-17-idle-before.json) | [Updated fc3ce45](benchmarks/2026-12-17-idle-after.json) |
|---|---:|---:|
| One process, physical MiB | 169.3 | 104.1 |
| One process, CPU % | 1.04 | 1.04 |
| One process, interrupt wakeups/s | 136.2 | 148.7 |
| Ten processes, physical MiB | 1,691.1 | 643.3 |
| Ten processes, CPU % | 8.79 | 1.24 |
| Ten processes, interrupt wakeups/s | 1,441.2 | 153.5 |
| 100 MiB mixed output, s | 1.019 | 1.022 |
| One million numbered lines, s | 1.042 | 1.050 |

Ten processes used 62% less physical memory, 86% less CPU and 89% fewer interrupt wakeups. One foreground process recorded 9% more wakeups with essentially unchanged CPU. Both output times changed by less than 1%.

The table links to raw reports with the checkout path replaced by `$REPO`. Both runs used the harness at `0737220` with `--app <Release app path> --metrics idle,ten,throughput --layout windows --runs 3`. We repeated the baseline after the harness changed so the scripts match.

Each window measured 900 × 600 pt with a 111 × 31 grid. Idle samples cover ten seconds after five seconds of settling. CPU uses one core as 100%. The ten-process rows sum ten overlapping GUI processes. Output timing ends on a terminal status reply. Three samples give limited evidence about small timing changes.

### What changed

**Wakeups.** In a separate two-process profile, the rear process woke 147 times/s on main. A two-second `sample` showed a running `CVDisplayLink` and renderer activity while the main thread mostly waited for events. A window losing key status could retain its first responder, leaving libghostty focused and blinking the cursor. Gastty now forwards focus and visibility for attached panes and marks detached tabs invisible. The rear process then had no sampled display-link thread and woke 0.75 times/s, while the front process woke 139 times/s.

App ticks already ran only on libghostty wakeups. The tab bar timer runs only during drag autoscroll. The samples showed no idle polling or Sparkle activity.

**Memory.** `vmmap -summary` showed 64.2 MiB of CG images per process. Using the bundled icon alone (`11c8d16`) cut this to 160 KiB and physical footprint to about 103 MiB, with the rear process still waking 145 times/s. With the window changes, `footprint` showed roughly 1.6 MiB of unmapped graphics memory in the rear process versus 41 MiB in front. Both retained three IOSurfaces totaling 22.5 MiB. libghostty installs its own layer, so Gastty no longer creates a temporary Metal layer.

## Defaults

**Cursor blink is on.** A blinking cursor wakes the renderer and starts the display link about 1.7 times a second in the focused window. Bench-3 measured idle interrupt wakeups of 16.8/s with blink on against 15.2/s with it off, about 10%, so Gastty keeps the livelier blinking cursor. Set `cursor-style-blink = false` to turn it off.

**Scrollback stays at Ghostty's 50 MB per surface for now.** A lower limit is a possible improvement. The [1.4 recheck](benchmarks/2026-12-17-ghostty-1.4-recheck.json) measured RSS growth after one million lines of 47.2 MiB at 50 MB against 5.0 MiB at 10 MB, with the same throughput. Physical growth was small in both cases. `scrollback-limit-bytes = 10000000` keeps more than 100,000 typical lines, and would save about 42 MiB of RSS per busy pane.
