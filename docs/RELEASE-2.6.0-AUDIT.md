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

On the final production source, the healthy receiver decoded 280 of 290 markers at 181 ms p95 with zero shared video drops. The two-receiver test measures isolation when one output is congested. The single-output cases ran within budget and did not show a speedup. Normal platform and player latency is outside these fixtures. [Benchmark data and commands](benchmarks/2.6.0/README.md)

**Recording finalization.** In the first signed package, recording a dedicated test window with the file-size display running produced an empty-take error, even though FFmpeg exited successfully and its staging file contained 242,292 bytes. Re-reading Foundation's cached file-size resource returned the old zero value. Source tests that omitted the studio file-size poll had missed this defect.

**Audio continuity.** A hosted macOS runner exposed a stall that cleared a microphone packet still waiting for its configured 300 ms sync delay. A forced 100 ms pause reproduced the loss on the M6. Recovery now advances only expired playback slots, keeps the pending delay, and timestamps new capture input. The original mute and device-change assertions and forced-stall tests using the production mixer with an injected monotonic clock cover both fresh desktop and delayed microphone audio. A sustained-input fixture also exercises the actual capture callback and 20 ms timer.

A second fixture inserted fresh microphone and desktop audio between two mixer recovery callbacks after 240 ms and 400 ms stalls. On the initial 2.6 candidate, that audio reached output in 241–403 ms because the mixer inserted the same gap twice. Using the reconstructed buffer endpoint brought all four measurements to 24.6–25.0 ms.

**Software receiver recovery.** On a static source delivering three frames per second, a 30-frame GOP could outlast the broadcast. A late receiver acquired only audio. Forcing an H.264 IDR on the next available frame at the configured time interval restored 24 decoded video frames and 363 AAC packets over 7.736 s on the late receiver. The healthy receiver decoded 28 video frames and 426 AAC packets over 9.087 s. The original moving-scene recovery checks also passed.

**Software clock recovery.** During an earlier endurance run, the tenth session recorded 1,664 frames locally but each receiver decoded only 222 frames over 56 seconds, with 1,126 publisher drops. A one-second pause of just the disposable producer reproduced the failure. FFmpeg advanced the video clock across the missing time while deriving the audio clock from samples received. An intermediate FFmpeg audio filter restored full-rate video but lost approximately two seconds of PCM when a picture arrived only three times per second. The final app interleaves capture-timestamped NV12 and PCM into one Matroska input. Both tracks share a monotonic capture clock and keep independent sample coverage. In a controlled 1.5-second gap test, each receiver went from one to 60 decoded video frames in the two-second recovery window. Final audio/video timestamp skew fell from 1,500 ms to 19 ms. At 3 fps the same test delivered all six pictures in the recovery window, the post-gap 1 kHz audio tone, and 61 ms ending skew. The regression decodes both receivers, checks the audio gap and measures post-gap video cadence. Thirty restart cycles left the descriptor count at 12. After a one-second reader stall, queued PCM outside the send budget was discarded before the next packet header. A five-second startup timeout still diagnoses an encoder that fails to read its input.

**Audio under writer pressure.** When a sparse-video reader paused for 180 ms, the old eight-block audio queue could retain only 160 ms of PCM. It dropped 32 fresh blocks and decoded 10.752 seconds of 11.500 seconds submitted. The bounded writer now keeps recent audio up to the selected latency budget. The same receiver decoded 11.541 seconds including AAC framing. A separate scheduling delay at the source previously caused 90 real audio blocks to be rejected by an inferred clock. The mixer now forwards capture-slot timestamps. The delayed-source fixture decoded 11.541 seconds, up from 9.685 seconds. A blocked-reader test checks that expired samples disappear, six pre-ready blocks and twelve still-fresh blocks survive, and restarting isolates the two sessions.

**Destination editing.** Two edits from the same rendered card could replace each other's server or key. A regression fixture captured both bindings before applying either edit. A separate native editing fixture typed a 42-character test address. The previous control lost focus at the first `@`. The single secure editor preserved the caret and complete value. Secret material stays masked during both recording and streaming.

**Progress and diagnostics.** Raw encoder statistics and receiver indices are parsed into validated metrics before diagnostic redaction. A fixture emitted progress and a route failure with short, synthetic URL query values. Both callbacks now arrive with the correct numbers and the emitted log hides the test key. RTMPS outputs request peer certificate verification per destination, including mixed RTMP/RTMPS tee outputs. Actual TLS behavior depends on the operator's FFmpeg backend and trust configuration.

## Studio evidence

[2.5.2 studio](https://github.com/ShadowfetchStudio/streamshadows/blob/0e33062/docs/images/studio-dark.png) · [2.6.0 studio](images/studio-dark.png) · [compact live and paused recording](images/studio-compact.png) · [permission recovery](images/studio-setup.png) · [light appearance](images/studio-light.png)

## Signed package checks

The first packaged reproduction used a synthetic AppKit window, the installed user's capture grant, and FFmpeg 9.0.2. The corrected finalizer and file-size display use fresh filesystem metadata. An unreadable staging file is retained for recovery. The regression suite primes Foundation's zero-byte cache before adding media. A separate eight-second real-encoder workload observed 31 size polls, four distinct nondecreasing sizes, 2,741,371 bytes finalized and zero input drops.

The build-23 ZIP with the finalizer correction was then retested through the studio's controls. ScreenCaptureKit acquired only the generated test window. The app sent to a local receiver and recorded simultaneously using hardware H.264 and 48 kHz AAC. A transient launch configuration and FFmpeg wrapper restricted the test to loopback. The operator's channels stayed offline. After pause and resume, the studio displayed the saved path and enabled Reveal Last. FFprobe decoded 224 video and 350 audio frames from the 7.472 s MKV, and 275 video and 426 audio frames from the 9.155 s receiver FLV. The temporary destination key was removed.

The signed arm64 executable grew from 5,446,992 to 5,611,984 bytes. The ZIP is 3,312,467 bytes with SHA-256 `3e1f65fcd1c2d71611822b08b5298047bfe99d8f18c5b3d77c1dc0270e00cc57`. The app's identifier, designated signing requirement, entitlements and minimum system version match the previous installation. It uses the established Apple Development signature. Developer ID distribution and notarization require a different identity.

The installed studio opened the attached TONOR TC777 USB microphone during a separate offline check with all destinations disabled. Core Audio reported the input active while the studio held it and inactive after quitting. The studio meter read Silent. This verified device selection, permission, activation and release. Audible microphone quality and headphone playback remain unverified. macOS reported no connected camera. A macOS 14 host and public-platform player measurements were also unavailable. The M6 exercised real ScreenCaptureKit capture and both encoders. Synthetic media provided repeatable non-silent audio, camera and PiP workloads.

## Release suite

On the shipping source, the local release suite with stress and compositor benchmarks enabled reported 128 tests, four opt-in skips and zero failures in 374.35 seconds. The four opt-ins cover studio images, network latency, restart after congestion and mixed-media endurance. The image generator rendered all six studio appearances and sizes in 2.04 seconds. Every image matched the committed reference pixel for pixel. The restart-after-congestion test also passed in 57.24 seconds. The two 30-second final network measurements are recorded in the [benchmark data](benchmarks/2.6.0/README.md).

GitHub also passed its unit and workflow checks, all 22 software media cases and the ad-hoc signed archive check. In the sparse 3 fps hosted test, all 34 submitted pictures arrived. Both capture-gap cases decoded 11.541 seconds of AAC from 11.500 seconds submitted, including encoder padding. In the 30 fps case the hosted CPU delivered 284 of 345 submitted pictures and the tracks ended 20 ms apart. [Hosted checks for the shipping source](https://github.com/ShadowfetchStudio/streamshadows/actions/runs/47837640731)

The full local suite also passed with the new byte-preserving receiver (128 tests, four opt-ins skipped, 377.50 seconds). The stalled-reader test now gates each reader phase and acknowledges PCM delivery before stopping the publisher. A scheduler that stretched nominal 20 ms sleeps to 65 ms caused the former test to exceed its own 500 ms freshness window. The synchronized test passes under the same delay. Negative controls still failed when an eight-block queue lost fresh samples or expired samples survived. All 15 targeted queue, startup and restart cases passed. A clean source export at `eec9586` repeated the complete stress suite in 370.93 seconds (128 tests, four opt-in skips, zero failures), then built, signed and checksum-verified a separate ad-hoc CI archive.

The release completed 59 stream-and-record sessions in 3,602.28 seconds (60.04 minutes) in one test process. Each session sent generated screen and camera frames with changing PiP settings to two 720p30 x264 loopback receivers. Local recording alternated quality and rotated MP4, MKV and MOV, with a pause and resume in every session. FFprobe decoded H.264 and AAC in all 177 outputs, totaling 261,950 video frames and 456,639 decoded audio frames across all files. The first receiver KiB arrived in 209 ms p95. [Full endurance measurements](benchmarks/2.6.0/README.md#mixed-media-endurance)

## Installed application

The final signed ZIP was built from production revision `5244ce1`. The extracted studio recorded the generated window for 3.433 seconds and finalized a decodable H.264/AAC MKV with 103 video frames and 159 audio frames. The previous 2.5.2 studio was offline before replacement. Installation verified the previous bundle against its backup, compared the signing requirements and entitlements, and atomically swapped the verified bundle into Applications.

The installed build then streamed and recorded the same isolated window concurrently using the software encoder. The first FFmpeg receiver used a one-microsecond discovery window and saved only an audio stream. The same discovery settings reproduced the loss on a nonseekable copy of the receiver input. Direct capture retained all 5,895,785 FLV bytes before track selection, with identical input and output hashes. During a deliberate 1.503-second interruption to the test-configured app, the receiver saw a 1.531-second video gap and a 1.482-second audio gap. It decoded 62 pictures in the first two seconds after video resumed. The ending track timestamps differed by 33 ms. The receiver decoded 472 video and 742 audio frames from the 17.232-second 720p30 FLV. Pausing and resuming only the local recording produced a 15.682-second MKV with 469 video and 735 audio frames. Both audio tracks decoded at 48 kHz. The fixture credential was removed. A normal relaunch from `/Applications/StreamShadows.app` restored the original destination, single-window mode and 1080p30 profile. Screen, camera and microphone grants remained visible. The installed executable matched the signed package byte for byte. In the restored offline studio with no window selected, 13 samples over 60.18 seconds measured process CPU at 0.33% of one core and resident size at 125.6 MiB throughout.

The private rollback folder `dist/rollback-before-2.6/` on the verification machine contains the old signed application and the original pre-migration `preferences.plist`. Use this original export with the previous bundle. The later pre-swap export is retained separately. [Rollback procedure](DEVELOPMENT.md#upgrade-and-rollback)
