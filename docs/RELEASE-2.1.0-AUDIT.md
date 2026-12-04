# StreamShadows 2.1.0 release audit

Apple silicon only. Baseline revision `ccf8075` is the merge that shipped 2.0.0 build 14. This release is 2.1.0 build 16. Build 15 was the on-device release candidate. The deployment minimum is macOS 14.

## Baseline

The installed 2.0.0 app passed strict signature verification and opened offline on the physical Mac. The Sources inspector showed both connected displays, an incoming frame from the selected display, the selected USB microphone, and granted camera, microphone and screen permissions. Switching to Output showed the saved 1080p30 VideoToolbox preset and the installed FFmpeg. The release ZIP and a private copy of preferences were preserved before attempting replacement.

The initial full release-mode suite discovered 81 tests. Eight were opt-in skips. Five VideoToolbox-dependent cases failed in the command runner, which denied the compression session with error -12903. Software media, disk, preference, capture and workflow tests ran in the same environment. These measurements use macOS 27.2.1, Xcode 27.1, Swift 6.4 and FFmpeg 9.0.2. Results from packaged GUI applications are identified separately.

## What changed under load

At 720p30, the original publisher held up to six in-flight raw video frames. When the writer fell behind, the newest arrivals were discarded while old pictures waited. The new writer completes its current frame and always takes the newest waiting frame. It releases the replaced buffer immediately and accounts for that drop in the studio.

The final software trials compared 2.0.0 with the integrated 2.1.0 publisher, including both capture clock fixes. Both used the same Mac, synthetic source, x264 encoder and decoded RTMP pixel detector. A test-only relay limited raw input consumption to 15 fps. Each trial observed eight changes over 9.74 seconds under pressure, tested recovery on the same connection, and measured a separate steady 720p30 stream. Each cell reports the median of three run medians.

| Software H.264 workload | 2.0.0 | 2.1.0 | Difference |
| --- | ---: | ---: | ---: |
| Encoder backpressure, milliseconds | 534.45 | 197.03 | 63.1% lower |
| After recovery, milliseconds | 201.97 | 165.63 | 18.0% lower |
| Steady 720p30, milliseconds | 87.39 | 91.55 | 4.8% higher |

All 24 loaded changes arrived in each version. Pressure-phase input drops were 148/148/148 on 2.0.0 and 149/149/148 on 2.1.0. These tests end at a local decoder. A viewer-side YouTube comparison requires the same platform settings and playback conditions.

For a separate 1080p full-size opaque window, the Quartz compositor’s median service time fell from 1.628 to 0.426 ms (130 samples after warmup). The 95th percentile fell from 2.227 to 0.510 ms. A simulated half-second source-audio backlog delayed a marker by 483–484 ms in 2.0 and 102–104 ms in 2.1, for both microphone and desktop audio. These are component timings.

Three alternating native VideoToolbox pairs on the M6 measured **574.45 to 261.11 ms (54.5% lower)** during the 720p30 backpressure workload. After the reader recovered, the three-run medians were 209.06 ms and 211.30 ms. In the separate unthrottled controls, the medians were 191.44 ms and 225.37 ms. See the [per-trial results](QA.md).

## Packaged workflows

The first installed candidate (build 15) restored both displays, the selected USB microphone, saved gains, the 1080p30 hardware preset and the YouTube destination. The preflight control opened Output from Focus Preview. The local check decoded all eight pulses on three consecutive runs. The window picker captured the native QA window and reported incoming frames. A recording started through the native save dialog, paused, resumed, finalized and decoded completely as a 4.12-second 1920×1080 H.264 MP4 with 48 kHz AAC. Full-screen capture, the saved recording directory and the original empty window preference were restored afterward.

Seven native hardware XCTest scenarios passed on both build 15 and the final build 16 sources. They covered a six-preset hardware/software matrix, dropped and late multistream receivers, standalone high-quality recording, comparative recording quality, constant bitrate and decoded loopback timing. Build 16 produced 2,742 kbps against a 3,000 kbps target on low-motion footage with zero input drops. The standalone hardware timing check received all eight changes with a 220.57 ms median and a 235.25 ms maximum. The extended matrix completed in 174.33 seconds.

After replacing the application with build 16, the running executable was verified at `/Applications/StreamShadows.app/Contents/MacOS/StreamShadows`. The installed bundle passed strict signature verification and matched the extracted release package. Using the installed app's controls, the operator captured only a synthetic test window, paused, resumed and stopped. A full decode of the 22.788-second MP4 succeeded with 683 H.264 frames at 1920×1080 and 1,068 stereo AAC frames at 48 kHz. The installed 1080p30 hardware latency check received eight changes, with a median of 218.0 ms and a maximum of 234.4 ms. All 13 inspected capture, mixer and output preferences matched the saved state after testing. The studio was left idle with its original display selected.

## Recovery, pitch and sync

A hosted run exposed a discrepancy between decoded audio and video duration after a receiver dropped. A controlled 1.8-second encoder suspension reproduced it. Unstamped raw PCM lost 63 callbacks, shortening audio by 1.26 seconds. The repair timestamps audio before queue eviction and fills missing intervals with silence. The recovery regression decodes both a white flash and a tone.

A second fixture limited filter processing to 90% of real time while both receivers stayed connected. Sampling the video clock during filtering put the flash about 0.54 seconds behind its tone. Build 16 timestamps frames on entry to FFmpeg. The matched flash and tone were 59.63 ms apart on the continuously connected receiver and 59.87 ms apart on the late receiver. The suspension fixture measured 46.29 ms after the same change.

The local recorder also needed a separate clock for PCM. A 140 ms delayed mixer tick compressed several callbacks into the same timestamps. A known 1 kHz tone then measured 665 Hz across the test window. Using ordered PCM samples with a new time origin after resume restored 1,000 Hz across all 3,200 decoded samples. The test also checks 180 ms of initial microphone delay, a 160 ms gap after resume, image orientation and the effect of pause on file duration.

## Endurance on the M6 Mac mini

Each run repeatedly recorded to MP4, MKV or MOV while publishing 720p30 software H.264 to two local RTMP receivers. Sessions rotated between a synthetic screen, camera and picture-in-picture, exercised pause and resume, and decoded all three outputs. The first two runs covered successive candidates. The final 15-minute run used the production sources at `f53b6d7`, including the input-video and recorder clock fixes. The runs overlapped other release checks on the same Mac.

| Source | Elapsed | Sessions / decoded files | Input drops / first receiver frames | First media p95 | Test-family CPU | XCTest / largest child peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Early 2.1 candidate | 3,602.3 s | 57 / 171 | 386 / 95,889 | 277 ms | 85.7% | 50.1 / 99.2 MiB |
| Timestamped audio candidate | 3,607.7 s | 57 / 171 | 42 / 95,688 | 242 ms | 82.7% | 94.2 / 98.7 MiB |
| Final build 16 | 902.6 s | 15 / 45 | 10 / 23,763 | 234 ms | 79.4% | 47.5 / 98.1 MiB |

All three runs passed. First media measures time to the first kilobyte at the receiver. The picture-change tests above measure decoded latency. CPU is cumulative across the test host and its child processes, with one fully occupied core equal to 100%.

## Coverage

| Component and workflow | Evidence and coverage |
| --- | --- |
| Display and single-window capture | Physical two-display discovery, display selection, actual window recording and switching back to the original monitor. Tests cover resizing, Retina padding, title changes, ambiguous recovery and a missing first frame. Exclusive fullscreen play remains a field test. |
| Camera, PiP and composition | Synthetic camera, screen and PiP in the media matrix. Regression checks cover camera replacement, mirroring, window transparency, cropping, fallback rendering and suspended preview. The physical camera feed was not recorded. |
| Audio mixer, gates, mute, delay and monitoring | Synthetic stereo PCM verifies source switching, sample-rate changes, delayed microphone cleanup, backlog freshness, and output while silent. USB microphone enumeration was verified. Headphone monitoring and acoustic lip-sync require a physical listening check. |
| Scenes, keyboard, menu and lifecycle | Scene persistence, dispatch and shortcuts reviewed. Tests cover reconnect cancellation, countdown, paused and simultaneous output, and menu-bar state when the window is closed. Focus Preview and restoration were exercised in the app. Sleep assertions were reviewed without putting the user's Mac to sleep. |
| Output, FFmpeg discovery and local diagnostics | Real software and hardware encoders, missing-executable and cancellation tests, eight decoded picture changes and real Output navigation. UI fixtures cover compact and wide windows, light and dark appearances. |
| Destinations and credentials | Test Keychain and isolated defaults cover signed addresses, migration failure/retry, numeric keys, and redaction. Bar and inspector distinguish source, encoder, and destination problems. Provider account credentials were never supplied to a test receiver. |
| Recording and output files | Actual GUI record/pause/resume/stop and independent H.264/AAC decode. The test matrix covers MP4, MOV and MKV, simultaneous publishing, quality, interruption and disk reserve. Destination tests check existing file metadata, new files arriving during a take, symlinks and directories. Both APFS and the connected exFAT volume were exercised. |
| RTMP, reconnect and timing | Independent loopback receivers, interrupted and late receivers, permanent outage, startup failure and constant-bitrate workloads. Delayed encoder reads and recovery are measured against actual decoded media. |
| Release, permissions and compatibility | Verified native arm64, signed entitlements, archive extraction, checksum and public-signing rejection for ad-hoc builds. Existing screen permission worked on the test Mac. First-run consent on a clean Mac, physical hot-plug, macOS 14 runtime and notarized distribution were not tested here. |

## Publication checks

The signed package contains a thin arm64 binary with the hardened runtime. Build 16 uses production source revision `f53b6d76e0fb2b5add9a9428d0b6e5250b0dd1c2`. The remaining release changes are documentation. GitHub's [macOS run on those sources](https://github.com/ShadowfetchStudio/streamshadows/actions/runs/47254264719) passed 76 unit and workflow tests, 13 software media integration tests and two decoded-latency tests. One opt-in test was skipped. CI also extracted and verified the archive, then checked that the public packaging command rejected an ad-hoc signature.

The [2.1.0 release](https://github.com/ShadowfetchStudio/streamshadows/releases/tag/v2.1.0) contains the signed archive and its checksum. The archive SHA-256 is `efb628693b92d328f93901b5a74368fda640e2afae3d716492b4609be11daa4a`. The extracted executable SHA-256 is `ec8e6b5d5c2510952b7c2f9306c7691ac1539a90594c0789d971644c4003ce72`.

## Compatibility and security

The package uses Apple frameworks without third-party Swift dependencies. The external FFmpeg installation belongs to the user. Release builds use the established Swift 6 language mode and target macOS 14. The tested FFmpeg installation advertises TLS peer verification by default. An RTMP destination without TLS still sends its data in cleartext. During a broadcast, local processes with access to FFmpeg arguments can see the stream destination. Use a trusted encoder binary.

The release retains the bundle ID, signing team and hardened-runtime entitlements. Public packaging checks the actual signed entitlements, thin arm64 architecture and the signing requirement before it generates a ZIP. The existing Apple Development identity is available on this Mac. A Developer ID Application identity and notarization credentials were unavailable.

[Previous screenshot, dark](https://github.com/ShadowfetchStudio/streamshadows/blob/v2.0.0/docs/images/studio-dark.png) · [Previous screenshot, light](https://github.com/ShadowfetchStudio/streamshadows/blob/v2.0.0/docs/images/studio-light.png) · [Current dark studio](images/studio-dark.png) · [Current light studio](images/studio-light.png)
