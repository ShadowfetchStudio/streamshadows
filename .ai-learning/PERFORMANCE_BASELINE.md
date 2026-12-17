# Performance baseline

**[Round 13 · Two local destinations](CRUCIBLE_2026-12-17_R13.md)** · The 857.606 s local recording decoded with 25,728 video and 40,201 audio packets. Maximum timestamp intervals were 34 ms for video and 22 ms for audio. Across 58 samples the largest reported test process footprint was 38.0 MiB and the largest aggregate child footprint was 132.4 MiB. The final sample reported 43 dropped frames. Child processes changed during recovery, so their sampled CPU seconds cannot establish total family CPU or a speedup.

**Round 12 · 3.6.1 build 46** · [Review](CRUCIBLE_2026-12-17_R12.md). Paired real-time encodes of the publisher's x264 command. At 720p30 (20 s, 4 pairs), cycles fell from 15.08 G to 13.66 G, instructions from 37.69 G to 36.26 G and peak footprint from 55.8 to 50.3 MiB. SSIM rose from 0.99404 to 0.99434. At 1080p60 (8 s, 3 pairs), cycles fell from 17.36 G to 14.86 G, and all 480 frames were encoded in real time.

**Round 11 · 3.6.1 build 45** · [Review](CRUCIBLE_2026-12-17_R11.md). The first full run under concurrent load had three failed assertions in one sparse video late-join test. Decoded audio lasted 8.66 seconds instead of 9, and the tone check found 2,095 of 3,200 samples. This could indicate scheduling pressure or a publisher defect. The focused retry passed both tests in 9.49 seconds. The final full run also passed the late-join test in 9.43 seconds.

**Round 10 · 3.6.1 build 44** · [Review](CRUCIBLE_2026-12-17_R10.md). Two software loopback receivers at 720p30 ran through 6 cycles in 605.06 seconds. Startup, encoder and send drops totaled 0, 13 and 0. Family CPU averaged 109.5% of one core. Test RSS ended at 141.8 MiB with a peak of 157.2 MiB. Child peak was 108.6 MiB.

**Round 9 · 3.6.1 build 43** · [Review](CRUCIBLE_2026-12-17_R9.md). Two software loopback receivers at 720p30 ran through 6 cycles in 607.12 seconds. Startup, encoder and send drops totaled 0, 13 and 0. Family CPU averaged 80.3% of one core. Test RSS ended at 38.3 MiB with a peak of 142.3 MiB. Child peak was 103.2 MiB.

**Round 8 · 3.6.1 build 42** · [Review](CRUCIBLE_2026-12-17_R8.md). Two software loopback receivers at 720p30 ran through 6 cycles in 605.02 seconds. Startup, encoder and send drops totaled 0, 16 and 0. Family CPU averaged 83.3% of one core. Test RSS ended at 130.8 MiB with a peak of 149.3 MiB. Child peak was 99.3 MiB.

**Round 7 · 3.6.1 build 41** · [Review](CRUCIBLE_2026-12-17_R7.md). On 720p30 software encoding with two local receivers, 4 cycles took 302.32 seconds. Startup, encoder and send counts were 1, 9 and 0. Mean family CPU was 82.0% of one core. Test process RSS ended at 58.5 MiB, peak 129.3 MiB. Child peak was 94.0 MiB. This shorter run cannot demonstrate a change in drop rate versus the half-hour baseline.

**Round 6 · 3.6.1 build 40** · [Review](CRUCIBLE_2026-12-17_R6.md). The release test ran 8 cycles in 1803.89 seconds at 720p30 with software encoding, alternating recording quality, rotating MP4, MOV and MKV, and feeding two local receivers. Drop counts were 0 on startup, 99 before encoding and 0 on send. Cumulative process family CPU averaged 87.1% of one core. Final test process RSS was 73.6 MiB with a peak of 145.5 MiB. The largest individual child peak was 129.5 MiB. These are harness measurements. Active video time excludes setup and verification.

**Round 5 · 3.6.1 build 40** · [Review](CRUCIBLE_2026-12-16_R5.md). See the minute samples, app process scans and action timings under Acceleration and Refinement.

Measured in this session (Darwin 27.2.0, Xcode 27.1, Swift 6.4, FFmpeg at `~/.local/bin/ffmpeg`), default suite only:

| Measurement | Value |
| --- | --- |
| `swift test -c release` wall time, cold scratch build | 3 min 57 s (build 36 s) |
| XCTest time for 208 tests | 199.9 s |
| `FADER 600 updates` (testFaderDragOnlyPersistsTheChangedGain) | 0.034 s |
| `LOCAL first media bytes` 720p30 VideoToolbox | 0.180 s, 0 drops |

Release-level numbers (latency, one-hour endurance, CPU comparison with 3.0.0) are in `docs/RELEASE-3.1.0-AUDIT.md` and `docs/benchmarks/3.1.0/`. They were produced by another agent and were not re-measured here.

## 3.2.0 cycle (2026-12-15, Claude)

Method: release build in a scratch folder, wrapped as a QA copy (`CFBundleIdentifier com.shadowfetch.streamshadows.qa`, ad-hoc signature, own preferences and Keychain items). `measure-launch` execs the binary, polls `CGWindowListCopyWindowInfo` every 2 ms for the first on-screen window taller than 300 pt, waits 10 s, then measures CPU time over 30 s and RSS (`ps`). The QA copy had screen-recording access on this Mac, so the "idle" figures include live display capture into the preview (no stream, no recording). Other agents were building on the same Mac, so CPU numbers are noisy. Baseline = bee1ea1 plus only the Keychain-service change (needed to run a QA copy safely).

| Measure (7 runs each, pooled median) | 3.1.1 baseline | 3.2.0 |
| --- | ---: | ---: |
| Exec to first window | 0.405 s (0.381–0.680) | 0.494 s (0.382–0.653) |
| CPU, 30 s after launch, preview running | 7.2 % (1.0–16.4) | 7.5 % (2.3–9.8) |
| Resident memory | 134.5 MB (125–157) | 107 MB (50–161) |

Reading: CPU and memory are within noise. First-window time may be up to ~90 ms slower (the two ranges overlap; the fastest 3.2.0 run was 0.382 s). Possible cause: the Settings scene and toolbar. Re-measure on a quiet machine before treating it as a regression.

| Build / tests | 3.1.1 baseline | 3.2.0 |
| --- | --- | --- |
| `swift build -c release` warnings | 0 | 0 (also clean with `-Xswiftc -warnings-as-errors`) |
| `swift test -c release` | 210 run, 12 skipped, 0 failed, 5 min 13 s cold | 227 run, 12 skipped, 0 failed, 3 min 54 s warm |

## 3.5 offline comparison · December 15, 2026

Four launches per build on one Mac, two per isolated QA identity. Release binaries with test IDs and ad hoc signatures, muted slate, no monitoring, desktop audio, microphone or global shortcuts. The first two launches per version were hours apart. The second pair ran consecutively. Read proc_pid_rusage at 5 and 30 seconds, converting CPU ticks with mach_timebase_info. Time to first visible window sampled via window list. Values are in launch order.

| Metric | 3.4 | 3.5 |
| --- | --- | --- |
| Interrupt wakeups in 25 s | 1870, 1997, 1801, 2032 | 224, 38, 95, 123 |
| CPU ms in 25 s | 69, 124, 67, 209 | 172, 21, 134, 109 |
| Footprint at 30 s in MiB | 77.8, 69.7, 80.6, 79.0 | 80.4, 78.9, 80.7, 78.5 |
| First visible window in ms | 546, 413, 580, 377 | 587, 381, 596, 520 |

Median interrupt wakeups fell from 77.34/s to 4.36/s. No disk read or write delta in the sampled windows. Median CPU time rose from 97 to 121 ms, footprint from 78.4 to 79.6 MiB and first window from 480 to 554 ms. Wide ranges, variable host load and warm caches limit attribution. The paired runs also showed fewer wakeups. Do not infer energy, GPU, cold launch or active capture improvements. Review the [Library benchmark and media tests](REVIEW-3.5.0.md) separately. Measurements preceded the final command-row identity change, which only affects open Quick Actions.
