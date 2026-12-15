# Performance baseline

Measured in this session (Darwin 27.2.0, Xcode 27.1, Swift 6.4, FFmpeg at `~/.local/bin/ffmpeg`), default suite only:

| Measurement | Value |
| --- | --- |
| `swift test -c release` wall time, cold scratch build | 3 min 57 s (build 36 s) |
| XCTest time for 208 tests | 199.9 s |
| `FADER 600 updates` (testFaderDragOnlyPersistsTheChangedGain) | 0.034 s |
| `LOCAL first media bytes` 720p30 VideoToolbox | 0.180 s, 0 drops |

Release-level numbers (latency, one-hour endurance, CPU comparison with 3.0.0) are in `docs/RELEASE-3.1.0-AUDIT.md` and `docs/benchmarks/3.1.0/`. They were produced by another agent and were not re-measured here.
