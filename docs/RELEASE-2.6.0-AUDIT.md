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
| Model initialization and first studio draw, median | 64 / 232 ms | 57 / 249 ms | Three fresh XCTest processes per revision. New preferences, in-memory credentials, 1220 × 780 native view. Draw includes initialization, layout and bitmap rendering. |
| Empty send queue, highest retained payload | 3,014,400 B | 0 B | Deallocator instrumentation across 800 packets, independent of allocator RSS |
| 240 ms mixer stall, stale speech packets played | 3 | 0 | Generated speech samples followed by silence and fresh input |

The two-receiver test measures isolation when one output is congested. The single-output cases ran within budget and did not show a speedup. Normal platform and player latency is outside these fixtures. [Benchmark data and commands](benchmarks/2.6.0/README.md)

**Recording finalization.** In the first signed package, recording a dedicated test window with the file-size display running produced an empty-take error, even though FFmpeg exited successfully and its staging file contained 242,292 bytes. Re-reading Foundation's cached file-size resource returned the old zero value. Source tests that omitted the studio file-size poll had missed this defect.

**Audio continuity.** A hosted macOS runner exposed a stall that cleared a microphone packet still waiting for its configured 300 ms sync delay. A forced 100 ms pause reproduced the loss on the M6. Recovery now advances only expired playback slots, keeps the pending delay, and timestamps new capture input. The original mute and device-change assertions and a new forced-stall regression cover both fresh desktop and delayed microphone audio.

A second fixture inserted fresh microphone and desktop audio between two mixer recovery callbacks after 240 ms and 400 ms stalls. On the initial 2.6 candidate, that audio reached output in 241–403 ms because the mixer inserted the same gap twice. Using the reconstructed buffer endpoint brought all four measurements to 24.6–25.0 ms.

**Software receiver recovery.** On a static source delivering three frames per second, a 30-frame GOP could outlast the broadcast. A late receiver acquired only audio. Forcing an H.264 IDR on the next available frame at the configured time interval restored 23 decoded video frames and 354 AAC packets over 7.545 s on the late receiver. The healthy receiver decoded 27 video frames and 418 AAC packets. The original moving-scene recovery checks also passed.

**Destination editing.** Two edits from the same rendered card could replace each other's server or key. A regression fixture captured both bindings before applying either edit. A separate native editing fixture typed a 42-character test address. The previous control lost focus at the first `@`. The single secure editor preserved the caret and complete value. Secret material stays masked during both recording and streaming.

**Progress and diagnostics.** Raw encoder statistics and receiver indices are parsed into validated metrics before diagnostic redaction. A fixture emitted progress and a route failure with short, synthetic URL query values. Both callbacks now arrive with the correct numbers and the emitted log hides the test key. RTMPS outputs request peer certificate verification per destination, including mixed RTMP/RTMPS tee outputs. Actual TLS behavior depends on the operator's FFmpeg backend and trust configuration.

## Studio evidence

[2.5.2 studio](https://github.com/ShadowfetchStudio/streamshadows/blob/0e33062/docs/images/studio-dark.png) · [2.6.0 studio](images/studio-dark.png) · [compact live and paused recording](images/studio-compact.png) · [permission recovery](images/studio-setup.png) · [light appearance](images/studio-light.png)

## Signed package checks

The first packaged reproduction used a synthetic AppKit window, the installed user's capture grant, and FFmpeg 9.0.2. The corrected finalizer and file-size display use fresh filesystem metadata. An unreadable staging file is retained for recovery. The regression suite primes Foundation's zero-byte cache before adding media. A separate eight-second real-encoder workload observed 31 size polls, four distinct nondecreasing sizes, 2,741,371 bytes finalized and zero input drops.

The build-23 ZIP with the finalizer correction was then retested through the studio's controls. ScreenCaptureKit acquired only the generated test window. The app sent to a local receiver and recorded simultaneously using hardware H.264 and 48 kHz AAC. A transient launch configuration and FFmpeg wrapper restricted the test to loopback. The operator's channels stayed offline. After pause and resume, the studio displayed the saved path and enabled Reveal Last. FFprobe decoded 224 video and 350 audio frames from the 7.472 s MKV, and 275 video and 426 audio frames from the 9.155 s receiver FLV. The temporary destination key was removed.

The signed arm64 executable grew from 5,446,992 to 5,616,304 bytes. The ZIP is 3,312,899 bytes with SHA-256 `eaf770dc5349bdef88dd2cdb00605ba04763daed93a6543b84cb98badd526589`. The app's identifier, designated signing requirement, entitlements and minimum system version match the previous installation. It uses the established Apple Development signature. Developer ID distribution and notarization require a different identity.

Capture from a connected camera, physical microphone monitoring, a macOS 14 host and public-platform glass-to-glass latency were outside the measured runs. The M6 test machine exercised physical screen capture and both hardware and software encoding. Synthetic media provided repeatable audio, camera and PiP workloads.

## Installed application

The final signed ZIP was built from production revision `7a52424`. The extracted studio recorded the generated window for 4.600 seconds and finalized a decodable H.264/AAC MKV with 138 video frames and 215 audio frames. The previous 2.5.2 studio was offline before replacement. Installation verified the previous bundle against its backup, compared the signing requirements and entitlements, and atomically swapped the verified bundle into Applications.

The installed build then streamed and recorded the same isolated window concurrently. The receiver decoded 274 video and 425 audio frames from the 9.085-second 720p30 FLV. Pausing and resuming only the local recording produced a 6.733-second MKV with 202 video and 315 audio frames. Both audio tracks decoded at 48 kHz. The fixture credential was removed. A normal relaunch from `/Applications/StreamShadows.app` restored the original destination, single-window mode and 1080p30 profile. Screen, camera and microphone grants remained visible. The installed executable matched the signed package byte for byte.

The private rollback folder `dist/rollback-before-2.6/` on the verification machine contains the old signed application and the original pre-migration `preferences.plist`. Use this original export with the previous bundle. The later pre-swap export is retained separately. [Rollback procedure](DEVELOPMENT.md#upgrade-and-rollback)
