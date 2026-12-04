# StreamShadows 2.1.0 release audit

Apple silicon only. Baseline revision `ccf8075` is the merge that shipped 2.0.0 build 14. This release is 2.1.0 build 15. The deployment minimum is macOS 14.

## Baseline

The installed 2.0.0 app passed strict signature verification and opened offline on the physical Mac. The Sources inspector showed both connected displays, an incoming frame from the selected display, the selected USB microphone, and granted camera, microphone and screen permissions. Switching to Output showed the saved 1080p30 VideoToolbox preset and the installed FFmpeg. The release ZIP and a private copy of preferences were preserved before attempting replacement.

The initial full release-mode suite discovered 81 tests. Eight were opt-in skips. Five VideoToolbox-dependent cases failed in the command runner, which denied the compression session with error -12903. Software media, disk, preference, capture and workflow tests ran in the same environment. These measurements use macOS 27.2.1, Xcode 27.1, Swift 6.4 and FFmpeg 9.0.2. Results from packaged GUI applications are identified separately.

## What changed under load

At 720p30, the original publisher held up to six in-flight raw video frames. When the writer fell behind, the newest arrivals were discarded while old pictures waited. The new writer completes its current frame and always takes the newest waiting frame. It releases the replaced buffer immediately and accounts for that drop in the studio.

All trials used the same Mac, synthetic producer, x264 encoder and decoded RTMP pixel detector. A test-only relay limited raw input consumption to 15 fps for 9.74 seconds, then released it during the same connection. Each revision had three eight-pulse trials under load. The table reports the median of the three trial medians.

| Workload | 2.0.0 | 2.1 publisher change | Difference |
| --- | ---: | ---: | ---: |
| Encoder backpressure, milliseconds | 493.79 | 193.81 | 60.7% lower |
| After recovery, milliseconds | 153.90 | 146.03 | 5.1% lower |
| Steady 720p30, milliseconds | 85.37 | 83.80 | 1.8% lower |

Under congestion the baseline trial medians were 480.9, 502.7 and 493.8 ms. The candidate produced 227.2, 176.6 and 193.8 ms. It discarded 148, 149 and 152 superseded input frames compared with 148 in each original trial. All 24 pulses arrived for each revision. No additional input frames were dropped in either recovery phase. A separate integrated candidate measured 195.29 ms under load and 85.59 ms at steady state. These are measurements up to a decoded frame on the Mac. A viewer-side YouTube A/B requires the same platform settings and playback conditions.

For a separate 1080p full-size opaque window, the Quartz compositor’s median service time fell from 1.628 to 0.426 ms (130 samples after warmup). The 95th percentile fell from 2.227 to 0.510 ms. A simulated half-second source-audio backlog delayed a marker by 483–484 ms in 2.0 and 102–104 ms in 2.1, for both microphone and desktop audio. These are component timings.

Three alternating native VideoToolbox pairs on the M6 measured **582.03 → 256.16 ms** under the same 720p30 backpressure workload. All three pairs cleared the 50% goal. At the restored input rate with the same connections, the median was 193.14 → 186.59 ms. See the [per-trial results](QA.md). The separate Output diagnostic at the saved 1080p30 hardware preset measured trial medians of 233.1, 251.0 and 242.9 ms on the old media path and 239.3, 249.7 and 218.4 ms in the new studio.

## Packaged workflows

On the physical Mac, the signed candidate restored both displays, the selected USB microphone, saved gains, the 1080p30 hardware preset and the YouTube destination. The preflight control opened Output from Focus Preview. The local check decoded all eight pulses on three consecutive runs. The window picker captured the native QA window and reported incoming frames. A recording started through the native save dialog, paused, resumed, finalized and decoded completely as a 4.12-second 1920×1080 H.264 MP4 with 48 kHz AAC. Full-screen capture, the saved recording directory and the original empty window preference were restored afterward.

Seven native hardware XCTest scenarios passed, including a six-preset hardware/software matrix, dropped and late multistream receivers, standalone high-quality recording, comparative recording quality, CBR and decoded loopback timing. The low-motion hardware run produced 2,742 kbps against the 3,000 kbps target with zero input drops.

## Coverage

| Component | Verification |
| --- | --- |
| Sources, screen/window identity, permissions, two-monitor selection | Physical app preflight and capture/workflow regressions. |
| Record, pause, resume, multistream and recovery | Real FFmpeg local receivers and decoded file inspection. |
| Settings, scenes, mic processing, menus, hotkeys and credentials | Isolated preference domains, injectable credential store, workflow tests and UI checks. |
| Native Output diagnostic | Eight decoded pulses, cancellation and missing executable covered. 1080p30 hardware check exercised from the packaged GUI. |
| Physical devices and platforms | Two monitors and a window capture verified. USB mic enumerated. Camera/mic content capture, a fullscreen game under load, external ingest and YouTube viewer playback were not exercised. |
| Distribution | Signed arm64 bundle, matching entitlements, extracted archive verification and SHA-256. |

## Compatibility and security

The package uses Apple frameworks without third-party Swift dependencies. The external FFmpeg installation belongs to the user. Release builds use the established Swift 6 language mode and target macOS 14. The tested FFmpeg installation advertises TLS peer verification by default. An RTMP destination without TLS still sends its data in cleartext. During a broadcast, local processes with access to FFmpeg arguments can see the stream destination. Use a trusted encoder binary.

The release retains the bundle ID, signing team and hardened-runtime entitlements. Public packaging checks the actual signed entitlements, thin arm64 architecture and the signing requirement before it generates a ZIP. The existing Apple Development identity is available on this Mac. A Developer ID Application identity and notarization credentials were unavailable.

[Previous screenshot, dark](https://github.com/ShadowfetchStudio/streamshadows/blob/v2.0.0/docs/images/studio-dark.png) · [Previous screenshot, light](https://github.com/ShadowfetchStudio/streamshadows/blob/v2.0.0/docs/images/studio-light.png) · [Current dark studio](images/studio-dark.png) · [Current light studio](images/studio-light.png)
