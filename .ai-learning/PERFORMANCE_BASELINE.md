# Performance baseline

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
