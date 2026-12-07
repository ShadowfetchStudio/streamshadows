# StreamShadows 2.6.0 release audit

## Baseline and scope

The starting revision was `0e33062` (2.5.2, build 22). GitHub's latest downloadable archive was 2.5.0. The existing 2.5.2 installation was running offline in single-window mode. The studio listed windows and reported granted screen, camera and microphone access. Its bundle and preferences were backed up before installation. Test images and media use fixtures. No personal screen content or destination credentials belong in this report.

Verification host: Apple M6, macOS 27.2.1, Xcode 27.1, Swift 6.4, arm64 FFmpeg and ffprobe 9.0.2. The baseline debug suite reported 101 tests, 9 opt-in skips, zero failures in 100.37 seconds.

## Coverage and verification record

| Surface | Risks reviewed | Evidence |
| --- | --- | --- |
| Studio window, menu bar, Broadcast commands | Keyboard access, focus, visibility, record and send state | Running-app inspection and native snapshots |
| Sources, display and window selection, device discovery | Window identity, permission loss, stale frames, reconnect | WorkflowTests, CapturePipelineTests |
| Camera, PiP, compositor, preview layer | Primary-source timing, render backlog, duplicate frames | Camera slot fixture and compositor tests |
| Audio mixer, microphone monitor, gain, gate, delay, ducking | Clock alignment, inactive sources, bounded samples, fader persistence | AudioTimingTests, WorkflowTests, audio fixtures |
| Destinations, settings, Keychain | Shared presets, locked storage, masked credentials, diagnostic redaction | StreamingPlatformsTests, StreamShadowsTests, WorkflowTests |
| Hardware and software publishing, RTMP tee, socket queue | Healthy receiver isolation, recovery, stale packets, queue lifetime | LiveSendQueueTests, UplinkLatencyTests, loopback media suite |
| Local recorder, containers, pause, countdown, concurrent output | Finalization failures, clock gaps, preserving existing files | PublisherIntegrationTests, EnduranceTests |
| Scene presets, user preferences, sleep assertion | Restore, rapid edits, active output transitions | WorkflowTests, code inspection |
| Build, runtime discovery, signing, package, install | Executable identity, previous settings, archive fidelity | Release workflow and local signing/installation checks |

## Compatibility and dependency review

The Swift 6.0 package manifest still targets macOS 14 and has no package dependencies. The release uses system frameworks through the existing Xcode toolchain. FFmpeg is supplied by the operator and is excluded from the downloadable bundle. Upstream lists 9.1 as stable. This upgrade keeps the tested encoder on the machine, including its current codec, TLS and library configuration. The build workflow retains a read-only token and a commit-pinned checkout action.

[FFmpeg stable releases](https://ffmpeg.org/download.html) · [FFmpeg advisories](https://ffmpeg.org/security.html) · [Swift toolchains](https://www.swift.org/install/) · [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit)

## Trust boundaries

The operator selects sources, destinations, files and an FFmpeg executable. The encoder runs with the user's permissions. Its argument vector includes the publishing URL during a stream. The app passes arguments without a shell, masks keys in diagnostics and removes FFREPORT from the encoder environment. The new persistence path moves server addresses containing user information, queries or fragments to a separate Keychain service. A legacy value is removed from preferences only after a successful Keychain write. A locked Keychain leaves the previous value recoverable and reports the failure. Removal turns off a destination and keeps the card available to retry if secret deletion fails.

Testing uses generated content, synthetic credentials and loopback destinations. External platforms' ingest, transcoding and player buffering require independent measurements.

## Reproductions and measurements

| Workload | 2.5.2 | 2.6.0 | Measurement boundary |
| --- | ---: | ---: | --- |
| Healthy receiver beside a severely throttled peer, p95 | 1,515 ms | 214 ms | Synthetic capture change to decoded 720p30 receiver marker over loopback, 30 s |
| Same healthy receiver, decoded markers | 74 / 290 | 278 / 288 | Dropped markers are excluded from latency percentiles |
| Single receiver, congested 1080p30, p95 | 406 ms | 454 ms | 45 s, passed the 2,000 ms budget |
| Single receiver, steady 1080p30, median run p95 | 113 ms | 154 ms | Three 30 s trials per revision, all below 400 ms |
| Camera-only frame arrival, median | 15.52 ms | 0.06 ms | 20 mid-slot updates, 30 fps, synthetic 16×16 source, Quartz compositor |
| 600 master gain changes, median | 52.30 ms | 25.39 ms | Three alternating release-mode fixtures per revision on the main actor, including preference writes |
| Empty send queue, highest retained payload | 3,014,400 B | 0 B | Deallocator instrumentation across 800 packets, independent of allocator RSS |
| 240 ms mixer stall, stale speech packets played | 3 | 0 | Generated speech samples followed by silence and fresh input |

The two-receiver test measures isolation when one output is congested. The single-output cases ran within budget and did not show a speedup. Normal platform and player latency is outside these fixtures. [Benchmark data and commands](benchmarks/2.6.0/README.md)

**Recording finalization.** In the first signed package, recording a dedicated test window with the file-size display running produced an empty-take error, even though FFmpeg exited successfully and its staging file contained 242,292 bytes. Re-reading Foundation's cached file-size resource returned the old zero value. Source tests that omitted the studio file-size poll had missed this defect.

**Destination editing.** Two edits from the same rendered card could replace each other's server or key. A regression fixture captured both bindings before applying either edit. A separate native editing fixture typed a 42-character test address. The previous control lost focus at the first `@`. The single secure editor preserved the caret and complete value. Secret material stays masked during both recording and streaming.

**Progress and diagnostics.** Raw encoder statistics and receiver indices are parsed into validated metrics before diagnostic redaction. A fixture emitted progress and a route failure with short, synthetic URL query values. Both callbacks now arrive with the correct numbers and the emitted log hides the test key. RTMPS outputs request peer certificate verification per destination, including mixed RTMP/RTMPS tee outputs. Actual TLS behavior depends on the operator's FFmpeg backend and trust configuration.

## Studio evidence

[2.5.2 studio](https://github.com/ShadowfetchStudio/streamshadows/blob/0e33062/docs/images/studio-dark.png) · [2.6.0 studio](images/studio-dark.png) · [compact live and paused recording](images/studio-compact.png) · [permission recovery](images/studio-setup.png) · [light appearance](images/studio-light.png)
