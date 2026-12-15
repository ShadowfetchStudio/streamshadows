# StreamShadows 3.0.0 verification

Build 28 · Apple silicon · macOS 14 or later

## Release build

The release was built from [06f67fd](https://github.com/ShadowfetchStudio/streamshadows/commit/06f67fd) on an Apple M6 Mac mini with 12 CPU cores and 24 GB of memory. The Mac ran macOS 27.2.1 with Xcode 27.1 and Swift 6.4. FFmpeg and ffprobe were both version 9.0.2. The starting point was [2.8.0, build 27](https://github.com/ShadowfetchStudio/streamshadows/commit/af5bce2).

The [local release run](benchmarks/3.0.0/checks.json) passed **173 tests with zero failures and zero skips** in 736.563 seconds. Across 148 media outputs, every measured track had strictly increasing decode timestamps. The test runner used synthetic inputs and loopback receivers. The opt-in updater check retrieved the existing public 2.8.0 release. No stream was sent to a public ingest service.

| Artifact | Result |
| --- | --- |
| ZIP | `StreamShadows-3.0.0-mac-arm64.zip` · 3,881,857 bytes |
| SHA-256 | `5bcba54126437e7b9b3d138354d82eded202a9c2eccdd43511e1908a00553384` |
| Executable SHA-256 | `3292564e7389363a1d92f67f0d3ff89dcace236706dad57e88f2184e666cea43` |
| Signature | Apple Development · team `MJ53Q33F9P` · hardened runtime · bundle `com.shadowfetch.streamshadows` |
| Extracted app | Strict signature and team checks passed. The arm64 executable, property list, entitlements and icon matched the build. The extracted app passed `--check-encoder` for VideoToolbox and libx264. |
| Upgrade | The updater installed the signed archive over a disposable copy of 2.8.0. Both the resulting 3.0.0 app and preserved 2.8.0 rollback bundle passed identity and version checks. An unsigned app, altered bytes and version downgrades were rejected. |

The ZIP contains the app only. Install FFmpeg separately. This development-signed build has no Apple notarization ticket. Gatekeeper may block first launch.

## Studio and media checks

| Area | Evidence |
| --- | --- |
| Sources, scenes and profiles | Checked vertical text composition, changes in WebKit snapshots, HTTPS-only navigation, protected widget addresses, preservation of legacy scenes and profile recall while idle. Muted title slates restart silent. |
| Mixer and recording | Decoded the mix, desktop and microphone tracks independently in MP4, MOV and MKV. Checked the samples sent to the headphone monitor against the outgoing mix. Verified master mute and relaunch persistence. The scheduled take test recorded portrait MOV while saving a replay. |
| File protection | Cut 30% off synthetic three-track recordings in each container. The repaired copies supplied decodable video and all three audio tracks, and every damaged original stayed byte-identical. Other checks covered disk errors, file replacement conflicts, same-second replay saves and active staging files. |
| Publishing | Tested all nine presets with VideoToolbox and software x264. Four loopback destinations received simultaneous streams with a separate high-quality local recording. Tests also exercised late joins, disabled routes, independent recovery, stalled peers and missing receivers. |
| Credentials | The receiver checked the exact RTMP application and publish name, including a query, Unicode and long keys. Command tests covered byte-by-byte fragmentation and identical patterns in media. A local TLS server with an untrusted certificate received no application data. Explicit server URL login fields remain visible to FFmpeg. |
| Interface | Compared 15 offscreen reference images including [portrait](images/studio-portrait.png), [recording](images/studio-recording.png), [one disconnected destination](images/studio-disconnected.png) and [all destinations offline](images/studio-no-output.png). |

## Loopback delay

The source changes a visual marker roughly ten times a second. Delay runs from generation to local decode. Missing markers have no latency sample, so delivery counts accompany the percentiles. All runs used Ultra-Low mode. Other local verification workloads shared this Mac.

| Test | Decoded / sent | Median | 95th percentile | Maximum |
| --- | ---: | ---: | ---: | ---: |
| [1080p30 VideoToolbox · congested, 180 s](benchmarks/3.0.0/h264_videotoolbox-1080p30-congested.json) | 1,728 / 1,739 | 266 ms | 468 ms | 832 ms |
| [720p30 VideoToolbox · slow peer, 45 s](benchmarks/3.0.0/h264_videotoolbox-720p30-slowPeer.json) | 425 / 435 | 186 ms | 206 ms | 221 ms |
| [1080p30 VideoToolbox · steady, 45 s](benchmarks/3.0.0/h264_videotoolbox-1080p30-steady.json) | 424 / 434 | 211 ms | 228 ms | 253 ms |
| [1080p30 x264 · steady, 45 s](benchmarks/3.0.0/libx264-1080p30-steady.json) | 433 / 435 | 158 ms | 189 ms | 203 ms |

The 180-second congestion test repeated ten seconds at 110% of the nominal stream rate followed by five seconds at 60%. The publisher reported zero dropped input frames. Median delay was 264 ms in the first ten seconds and 268 ms in the last ten. The slow-peer test limited the second destination to 12% of nominal capacity after startup and measured the healthy receiver. The two steady runs used an unpaced relay. The 45-second checks ran against the same publishing code before the final mute persistence change.

## Endurance and timing

The [continuous run](benchmarks/3.0.0/continuous-session.json) used the release source for 12 minutes of generated video at 720p30 with software x264, two RTMP receivers and one MP4 recorder. It paused and resumed the recorder at the end. All three files decoded. The first receiver averaged 29.99 fps, with 4 input frames dropped by the publisher. The largest difference between the final audio and video packet end times was 16.7 ms. Decode timestamps increased on both tracks of each file.

This sustained session ran alongside the repeated-session test, after the other encoder stress tests had ended. XCTest peaked at 257.7 MiB across setup, capture and full-file packet analysis. The largest individual child peaked at 110.4 MiB. These figures include test infrastructure. The [256 MiB budget](QA.md#acceptance-budgets) applies to repeated 55-second sessions.

The [one-hour repeated-session test](benchmarks/3.0.0/repeated-sessions.json) started earlier in development on [eaac701](https://github.com/ShadowfetchStudio/streamshadows/commit/eaac701). Later revisions changed headphone playback, replay rollover handling, preflight, preferences and UI. One XCTest process repeatedly started and stopped a single software encoder feeding two loopback receivers, alongside a separate local recorder. Sessions switched between generated screen, camera and picture-in-picture sources, paused and resumed the recorder and rotated MP4, MOV and MKV. Timing includes setup, teardown and decoding.

| Repeated-session measurement | Result |
| --- | ---: |
| Elapsed time | 3,602.53 s |
| Completed sessions / decoded outputs | 58 / 174 |
| 95th percentile time to first receiver file over 1 KiB | 145 ms |
| First receiver’s median frame rate | 29.94 fps |
| Publisher input drops / first receiver’s decoded frames | 78 / 95,376 (0.082%) |
| Largest total media per session | 65.8 MiB |
| Cumulative CPU, including waited-for children | 92.6% of one core |
| Peak XCTest / largest child | 181.4 / 101.9 MiB |
| Final XCTest resident / median after first five sessions | 148.2 / 122.7 MiB |

The publisher drop counter covers frames handed to the publisher. Rendering and encoding can also skip frames under load. The first receiver averaged at least 29 fps in 55 of 58 sessions. It averaged 26.5 fps in session 12, 28.3 fps in session 55 and 28.1 fps in session 56. Live output uses variable frame rate. The 95th percentile difference between nominal video duration (picture count divided by 30) and decoded audio duration was 3.23 seconds. That calculation treats every missed picture as a shorter timeline. Packet timestamps below measure the actual end times.

A separate ffprobe sample covered 123 finalized files from session 18 onward, matched to the test results by name and byte count. Across 516,199 decode timestamps, every track advanced in order. Absolute differences between audio and video packet end times were 37.9 ms at the 95th percentile and 63.2 ms at most.

## Scope and reproduction

The tests cover the local media pipeline. Real platform credentials, public playback, a physical camera or microphone, headphone hardware, permission prompts, Apple notarization and installation on a second Mac were outside this run. Tests of the studio interface used synthetic state. The package check started the signed executable without opening the main window.

See [Development](DEVELOPMENT.md#studio-3-checks) for the fixture paths and release procedure. Run these commands separately on an Apple silicon Mac with the required signing identity and media tools.

```sh
./scripts/verify-release-local.sh --extended
STREAMSHADOWS_ENDURANCE_SECONDS=3600 swift test -c release --filter testEnduranceMixedMedia
STREAMSHADOWS_ENDURANCE_SECONDS=720 STREAMSHADOWS_ENDURANCE_SESSION_SECONDS=720 swift test -c release --filter testEnduranceMixedMedia
./scripts/measure-uplink-latency.sh 1 45 slowPeer h264_videotoolbox 720p30
./scripts/measure-uplink-latency.sh 1 45 steady h264_videotoolbox 1080p30
./scripts/measure-uplink-latency.sh 1 45 steady libx264 1080p30
```

For the post-publication updater check, run `STREAMSHADOWS_VERIFY_GITHUB_VERSION=3.0.0 swift test -c release --filter testPublicUpdateMatchesApprovedVersion`. The test verifies the live archive in temporary storage and leaves any installed copy alone.
