# StreamShadows 2.3.0 Release Audit (Apple Silicon)

**Date**: December 4, 2026
**Version**: 2.3.0 (build 18)
**Platform**: Apple silicon (`arm64`), macOS 14.0+
**Test hardware**: Apple M6 Mac mini, 24 GB RAM, macOS 27.2.1, Xcode 27.1 (Swift 6.4), FFmpeg/FFprobe 9.0.2
**Baseline**: `v2.2.0` (build 17, commit `03dd5f0`), measured from a separate worktree with the same harness

---

## 1. Summary

The reported problem was stream latency that kept rising during YouTube broadcasts. It came from two unbounded buffers that 2.2.0 never drained. On an uplink slightly slower than the stream, every second of shortfall was kept and added to the delay. The 2.2.0 audit measured an idle loopback, which could not show this.

| Root cause | Where | Fix |
| --- | --- | --- |
| Encoded hardware packets went to an unbounded `DispatchQueue`. The 1-slot “latest frame” mailbox sits *before* the asynchronous encoder, so it never dropped anything. | `RTMPStreamer` (native VideoToolbox path) | `LiveSendQueue`: each packet carries its capture time. Video older than the budget (500 ms Ultra-Low, 1.2 s Balanced) is skipped to the next keyframe and an IDR is requested. Stale audio is skipped. The header is never dropped. |
| macOS auto-tunes the TCP send buffer up to 4 MB (`net.inet.tcp.autosndbufmax`), roughly 7 s of a 4.66 Mbps stream, all invisible to the app | FFmpeg RTMP socket | `-send_buffer_size` = 400 ms (Ultra-Low) or 1 s (Balanced) of stream bitrate, at least 192 KB so long round trips keep full throughput. Applied to single and multistream (tee) outputs. |
| The bitrate never adapted to the uplink | VideoToolbox | `AdaptiveBitrateController` lowers the bitrate by 30% when packets wait more than 30% of the budget above the machine's rolling delay floor, or when a drop occurs (2 s cooldown, floor 40% of the preset). It raises the bitrate by 15% after 10 calm seconds. VideoToolbox ignores CBR changes on a live session (verified), so the session is replaced. SPS/PPS go in-band on every keyframe, and the H.264 level is fixed so parameter sets stay stable. |
| Software x264: `-r 30` on wall-clock timestamps made FFmpeg invent duplicate frames, encode them at full CBR and fall further behind (speed 0.84× and dropping, picture frozen) | FFmpeg arguments | `-fps_mode vfr`: skipped frames stay skipped. Filter and encoder timebases are 1 ms so frames read in a burst keep distinct timestamps (found by CI on a slower runner, where a 1/30 timebase discarded about half the frames), and `fps=` tells x264's rate control the real frame rate |
| Audio timestamps counted emitted chunks, so lost chunks shifted later audio earlier relative to video | `RTMPStreamer` | `LiveAudioClock` derives chunk timestamps from the shared video clock and resynchronizes when the gap exceeds 3 chunks |
| Header showed “4 ms enc” (encoder time) while viewers fell seconds behind | UI | Shows **ms send** (capture to network handoff) and **Uplink limited · N kbps**. Stream Health uses both. |

## 2. Latency measurements

### Method (repeatable)

`Tests/StreamShadowsTests/UplinkLatencyTests.swift`, run by `./scripts/measure-uplink-latency.sh [runs] [seconds] [profile] [encoder] [preset]`. Everything stays on `127.0.0.1`. No traffic was sent to YouTube.

1. The real `FrameCompositor`, `AudioMixer` and `RTMPStreamer` publish to a local TCP relay. The relay forwards to a local FFmpeg RTMP receiver (`-listen 1`).
2. **Uplink model**: the relay paces upstream bytes. The `congested` profile runs at 110% of the stream bitrate (video + audio) for 10 s, then 60% for 5 s, repeating. That averages about 93% of what the stream needs, like busy Wi-Fi or a shared home uplink. It uses a 64 KB receive window. The `steady` profile does no pacing.
3. **Marker**: every 100 ms the synthetic screen shows a new 14-bit sequence number drawn as 16 bars (white and black guard bars). The receiver scales each decoded picture to 16×1 gray. Latency is the time from showing a marker to the first decoded picture carrying it. Out-of-order values are rejected as misreads.
4. Reports give median, p95, max, per-10-second windows, dropped frames and received kbps. The JSON for every run in this table is in [`docs/benchmarks/2.3.0/`](benchmarks/2.3.0/).

Baseline and release runs were **interleaved** (A, B, A, B…) because another workload was active on the Mac (load average 4–10). Absolute steady-state values therefore vary between runs (idle: about 112 ms; loaded: 180–290 ms). Comparisons are paired.

### Results: 1080p30, Apple VideoToolbox, Ultra-Low, single YouTube-style destination (the user's configuration)

Congested uplink, 90 s, mean of 3 interleaved runs per version:

| Metric | v2.2.0 | v2.3.0 | Change |
| --- | ---: | ---: | ---: |
| Median capture-to-decoded latency | 2,587 ms | **219 ms** | **−91.5%** |
| p95 | 4,417 ms | **1,393 ms** | **−68.5%** |
| Max | 5,298 ms | **2,086 ms** | **−60.6%** |
| Median of the last 10 s (shows growth) | 3,859 ms (still rising) | **217 ms** (flat) | **−94.4%** |
| Markers decoded | 811/871 | 850/871 | more fresh frames reach the viewer |
| Dropped/skipped video frames | 1 | 25 (≈1% of 2,700) | stale frames skipped by design |

In 2.2.0, every 10-second window was later than the previous one: 0.27 s → 3.9 s within 90 s, with no sign of leveling off. In 2.3.0 the windows return to about 200 ms after each dip. During the first seconds of a dip, delay briefly reaches 1–2 s while the bitrate steps down.

Other configurations:

| Run | v2.2.0 | v2.3.0 |
| --- | --- | --- |
| Software x264, congested, 90 s (2 runs) | Picture froze after the first dip. 123/872 markers decoded, max **47,956 ms** | 806/865 and 852/870 decoded, median 627 / 402 ms, p95 1,906 / 479 ms, max **2,351 / 2,089 ms**, last 10 s 394 / 407 ms (no growth). Software has no adaptive bitrate, so it skips frames instead |
| Hardware, steady, 60 s (paired runs) | 290 / 188 ms median | 262 / 188 ms median. Full 4.5 Mbps, 0 drops (no regression) |
| Software, steady, 60 s | 146 ms median | 158 ms median (within load noise) |
| Hardware 1440p60, congested, 60 s | — | median 117 ms, p95 1,122 ms, 7.95 Mbps delivered |
| Idle loopback pulse test, 720p30 hardware (existing test) | 92.7 ms (2.2.0 audit) | 59–65 ms median in this session's runs |

**Soak, congested uplink, 600 s, 1080p30 hardware**: 5,645 of 5,766 markers decoded, median 205 ms, p95 1,366 ms. First 10 s median 203 ms, last 10 s median 204 ms (no growth over 10 minutes). 70 frames skipped (0.4%). Before marker misreads were rejected, one sample read 9.1 s. The decoder was then hardened to ignore out-of-order values, and that run was not repeated.

### What this does and doesn't cover

These numbers cover the path StreamShadows controls, from capture to an RTMP ingest server. YouTube viewer delay adds ingest transcoding, CDN delivery and player buffering. Set **Ultra-low latency** in YouTube Live Control Room for the lowest viewer delay. No stream was sent to the user's channel.

## 3. Coverage matrix

| Component / workflow | Status | Evidence |
| --- | --- | --- |
| `LiveSendQueue`, `AdaptiveBitrateController`, `LiveAudioClock` | Verified | `LiveSendQueueTests` (9 tests): ordering, stale skip to keyframe, late keyframe re-request, header never dropped, memory cap, back-off/recovery, warm-up, loaded-machine floor, audio resync/monotonicity, FFmpeg arguments |
| Hardware live path (VT session swap, in-band SPS/PPS, fixed level 4.2/5.1, encoder start failure surfaced) | Verified | Uplink bench and soak; `testExtendedMatrix` all presets incl. 1440p30/60 multistream; `testDecodedLoopbackLatency`; `testHardwareGameplayLowMotionBitrateStaysConstant` (2,736 kbps of 3,000 target, 0 drops) |
| Software live path (`-fps_mode vfr`, 1 ms timebases, x264 `fps=`) | Verified | Uplink bench congested/steady; `testSoftwarePresetMatrix`; multistream recover/late-join/outage tests; `testSoftwareGameplayLowMotionBitrateStaysConstant` (2,910 kbps) |
| Multistream tee + per-target send buffer | Verified | `testExtendedMatrix` (4 destinations), `testTransientMultistreamDisconnectRecovers`, `testLateMultistreamReceiverJoinsRunningBroadcast` |
| Recording (MP4/MKV/MOV, pause, high quality, disk full) | Verified (unchanged code) | Stress suite, endurance soak |
| Hosted CI (`xcode-27` runner, 3 cores) | Verified | Software streaming/recording subset passes. On that runner 1080p x264 beside a recording encoder delivers 3–27 fps depending on the run; 2.2.0 hid the same shortfall with duplicate frames. x264 budgets bitrate per frame, so the starved runner also sends proportionally fewer bits (1.2–2.4 Mbps of 3 Mbps). That is deliberate: under congestion, skipped frames lower the bitrate so the uplink catches up. Timestamp-based budgeting (`force-cfr=0`) was tried and rejected because it refroze the congested x264 bench (max 23 s). CI checks only that frames keep flowing and that bitrate never collapses (>25%); local runs keep the 40% (70% stress) frame floor and the 75% bitrate floor |
| Unit/workflow suites | Verified | 67 tests, 0 failures |
| Full stress integration suite (`STREAMSHADOWS_STRESS=1`) | Verified | 24 tests (21 run, 3 opt-in skipped), 0 failures, 309 s |
| Mixed-media endurance (`STREAMSHADOWS_ENDURANCE_SECONDS=900`) | Verified | 902.8 s, 15 cycles, 0 failures, XCTest peak 132 MiB, largest child peak 102 MiB, about 78% family CPU, RSS returned to baseline between cycles |
| UI telemetry (ms send, Uplink limited, health) | Verified visually | Regenerated `studio-dark.png`, `studio-output.png`, `studio-light.png`, new `studio-uplink-limited.png` |
| Real ScreenCaptureKit, camera, microphone prompts | Manual / not automated | Needs an interactive session with granted permissions |
| Live YouTube ingest | Not run | No traffic was sent to the user's channel without permission |

Independent review: a separate reviewer read the change cold. It found a restart race, where a leftover drain from a previous session could clear a restarted session's queue and lose its header. It also found a send buffer too small for long round trips, a stale requested keyframe that was not re-requested, SPS drift across session swaps, and controller/encoder disagreement when a session swap fails. All five are fixed and covered by tests. The level fix initially broke 1440p hardware sessions. The stress matrix caught that, and it is fixed: level 5.1 applies above 8,704 macroblocks per frame. A failed hardware session now stops the stream with a clear message instead of sending nothing.

## 4. Security review

- **No new secrets surface.** The new log line contains only the bitrate. Benchmark reports contain only timings. Screenshots use synthetic data and the generic `/Users/studio` path.
- **Stream keys** remain in the Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) and are redacted from FFmpeg diagnostics and the visible log. As before, FFmpeg receives destination URLs as process arguments, so local tools that can inspect processes can read them (documented in the README).
- **Process and IPC**: the hardware path uses an anonymous stdin pipe. The software path uses `0700` temp directories with `0600` FIFOs. `FFREPORT` is stripped. `SIGPIPE` is ignored. Unused pipe ends are closed after spawn.
- **Signing**: hardened runtime, entitlements limited to camera, microphone and network client. No changes.
- **Repository**: the CI workflow pins `actions/checkout` by SHA with `contents: read` and `persist-credentials: false`. No tracked secrets.
- **Open items (unchanged)**: no Developer ID notarization. `main` has no branch protection on this public repository (an owner decision; not changed).

## 5. Dependencies

The Swift package has no third-party dependencies (system frameworks only). The toolchain is Xcode 27.1 / Swift 6.4, matching the hosted `xcode-27` runner. `actions/checkout` is pinned at v7.0.1. FFmpeg is external, and the local tests used 9.0.2. Upstream lists 9.0.3 as the latest 9.0 maintenance release and 9.1 as the newest stable series. Updating the user's FFmpeg is left to the user (it is installed outside the repository). The arguments added here (`-fps_mode`, `-send_buffer_size`) exist in FFmpeg 5.1 and later.

## 6. Packaging and installation

See the release notes on GitHub for the archive SHA-256 and signing identity. The local installation is at `/Applications/StreamShadows.app`. The 2.2.0 app and preferences were backed up before replacement (see the CHANGELOG and release notes for paths).
