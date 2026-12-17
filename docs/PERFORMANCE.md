# Gastty performance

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
