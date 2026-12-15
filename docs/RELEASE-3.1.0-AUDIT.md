# StreamShadows 3.1.0 verification

Build 29 · Apple silicon · macOS 14 or later

[Studio guide](../README.md#studio-31) · [Changes since 3.0](../CHANGELOG.md#310) · [Test results](benchmarks/3.1.0/checks.json) · [Reproduction](#reproduce-the-checks)

StreamShadows was built from [de14572](https://github.com/ShadowfetchStudio/streamshadows/commit/de145726c50103ba01aac77d5568c08660de4b73) on an Apple M6 Mac mini with 12 CPU cores, 24 GB memory, macOS 27.2.1, Xcode 27.1, Swift 6.4 and FFmpeg/ffprobe 9.0.2. The starting release was [3.0.0, build 28](https://github.com/ShadowfetchStudio/streamshadows/releases/tag/v3.0.0).

The extended release run passed **208 tests, with zero failures and zero skips** in 931.202 seconds. It checked 156 media timelines. Both tracks advanced in decode order on every check. The test suite used synthetic input and local receivers. No footage went to an external streaming service.

## Studio review

![Compact studio with an active stream and a paused recording](images/studio-compact.png)

At the same 1,220 × 780 window size, the [3.0 preview](https://github.com/ShadowfetchStudio/streamshadows/blob/v3.0.0/docs/images/studio-dark.png) occupied 637 × 358 pixels. The [3.1 preview](images/studio-dark.png) occupies 799 × 449 pixels, **57.3% more picture area** with the inspector and expanded mixer visible. This measures the displayed picture in the reference images. Output resolution stays the same.

| Workflow | What we checked |
| --- | --- |
| Layout | Compared 27 native offscreen renders, checking the whole window and each of 16 regions. The 900 × 640 layout keeps both stop buttons and both timers in view. Additional checks covered long names, 17 destinations, a portrait canvas, simultaneous [recovery messages](images/studio-recovery.png) and increased contrast. |
| Keyboard | [Quick Actions](images/studio-actions.png) uses the current text even when Return immediately follows a paste. Arrows, Return and Escape were tested with native events. Results omit credentials. Selecting a new service opens setup with the service still disabled. Repeated shortcuts preserve the optional preflight review and let a running stream stop promptly. |
| Composition | Native drag tests checked that [camera placement](images/studio-camera.png) commits only on a valid drop. Separate pixel checks covered all corners in both orientations. The [layer editor](images/studio-scenes.png) tracks the pointer as the handle moves. Continuous edits group into one undo. Scene changes and browser-layer removal clear history. |
| Preview and audio | The PNG export excludes [framing guides](images/studio-focus.png) and controls. The muted slate works without a device. Tests exercised the Metal and Quartz renderers, saved styles, meter readings at silence and full scale, headphone mix samples and separately decoded desktop and microphone tracks. |
| Recording and replay | Checked shorter highlights across keyframes and timestamp rollover, concurrent saves, timer cancellation, a scheduled portrait recording, and recovery from damaged MP4, MOV and MKV files. The [Library](images/studio-library.png) keeps interrupted takes visible and excludes them from Quick Look. A three-file keyboard check exercised selection, Space and ⌘F. |
| Destinations | The matrix exercised the nine presets with VideoToolbox and x264. Four local destinations shared one encoded stream while a separate high-quality recording ran. Additional tests stopped and restarted one route while other outputs continued. |

The studio uses native macOS controls and materials with availability checks for newer effects. The [design system overview](https://developer.apple.com/videos/play/wwdc2025/356/) and [SwiftUI design session](https://developer.apple.com/videos/play/wwdc2025/323/) informed the grouping of related controls and the space reserved for the picture.

## Problems caught during verification

- **Duplicate video times.** In the first candidate, seven receiver files each contained a repeated decode timestamp. In a separate diagnostic, forcing frames into the same millisecond produced 42 ties across 14 received files. The hardware clock now preserves distinct frame times, then returns to capture time. Repeating the diagnostic produced zero ties. Eighteen additional sessions checked 63 received files and 18 recordings without another tie. Reconnects and replays skip AAC packets that predate the opening keyframe.
- **Audio at startup.** The next candidate passed the suite, then failed two of 30 signed hardware preflights. Closing a gap could place the first AAC timestamp below zero. The sender now starts at the first delivered video frame and allows 22 ms for 1,024 AAC samples at 48 kHz. The delayed-start regression inserts a 245 ms pause and decodes the replay. Twenty fresh test processes passed the delayed start. The final signed executable also passed 100 consecutive launches of `--check-encoder`, each testing both hardware and software.
- **Busy destinations.** When a video packet expires, dependent pictures must wait for another keyframe. Audio can now continue during that wait. Losing only an audio packet leaves the video chain intact. Tests cover missed startup keyframes, expired video, late audio and recovery.

## Media under load

An earlier 12-minute trial overlapped the preset matrix and other encoder work. Its local recording ran for 720.52 s, but both receivers ended at 391.79 s. The available logs do not establish a single cause. The release checks below ran serially, with no other StreamShadows encoder test or build scheduled alongside them. The Mac also ran unrelated workloads.

The [12-minute retest](benchmarks/3.1.0/continuous-session.json) used 720p30 software x264. Each receiver decoded 721.11 seconds of media. The MP4 contained 720.49 s of media. The test paused and resumed the recorder near the end while both streams continued. The first receiver averaged 27.88 fps. The publisher reported 63 input drops (0.31% relative to one receiver’s decoded frame count). The largest difference between the final video and audio packet end times was 21.6 ms. A separate pass over the two raw FLV files found a maximum AAC interval of 22 ms and maximum video interval of 223 ms.

The [one-hour run](benchmarks/3.1.0/repeated-sessions.json) repeatedly started and stopped two RTMP receivers and a local recorder from one XCTest process. Each cycle used generated screen, camera and picture-in-picture content at 720p30, plus the mixer’s PCM audio. The recorder rotated MP4, MKV and MOV and alternated quality settings. Elapsed time includes setup, pause and resume, teardown and decoding. Memory and CPU values include the test harness.

| One-hour measurement | Result |
| --- | ---: |
| Elapsed time | 3,604.31 s |
| Sessions / decoded outputs | 57 / 171 |
| Time to first receiver file above 1 KiB, 95th percentile | 141 ms |
| Median / lowest first-receiver frame rate | 29.88 / 23.10 fps |
| Publisher drops / first-receiver pictures | 83 / 93,288 (0.089%) |
| A/V end gap, 95th percentile / maximum | 43.0 / 52.1 ms |
| Peak total media per session | 65.8 MiB |
| Mean CPU for XCTest and its child processes | 97.9% of one core |
| Peak memory for XCTest / largest child process | 182.5 / 135.5 MiB |
| Final XCTest resident / median after first five sessions | 127.0 / 131.0 MiB |

The repeated sessions met the [media budgets](QA.md#acceptance-budgets). The first receiver averaged below 29 fps in 10 of 57 sessions. The drop counter covers frames handed to the publisher. Render and capture can miss additional frames. Live output uses variable frame rate, so the end gap compares actual packet times, including duration.

The lowest-rate session was cycle 52. Both receivers decoded 1,295 pictures in 56.07 s. The separate recording held 1,663 frames in 55.45 s. The first receiver's video and audio ended 13.0 ms apart. A complete timeline can still have visibly less smooth motion.

### Comparison with 3.0.0

For a [matched recording check](benchmarks/3.1.0/matched-input.json), each version recorded the same 240 moving video frames and 400 stereo audio blocks twelve times. We balanced the order of the releases and launched a fresh test process for each trial. All recordings decoded moving pictures and a tone. Neither version dropped a frame.

The first eight trials showed median CPU usage of 44.45% of one core for 3.0.0 and 53.50% for 3.1.0. That crossed the 20% relative change threshold in the [test plan](QA.md#acceptance-budgets). The recording and test fixture code was unchanged. We ran sixteen additional trials and sampled the two processes separately at 6.25 seconds.

| CPU as a percentage of one core | 3.0.0 | 3.1.0 |
| --- | ---: | ---: |
| Median per version across all 24 trials | 38.45% | 38.90% |
| Median per version across 16 follow-up trials | 35.10% | 31.25% |
| Follow-up sample, test process | 2.48% | 2.32% |
| Follow-up sample, FFmpeg | 32.30% | 30.23% |

The separate process readings cover only the early part of each follow-up recording. The full-run measure includes startup, the eight-second capture and finalization. The initial increase did not repeat in the additional trials. The combined median for 3.1.0 was 1.17% above the 3.0.0 median. These short tests are sensitive to other work on the Mac.

The companion test measured the time from a simulated camera callback to a 16 × 16 Quartz composite. Across twelve runs per release, the median of the run medians was 0.100 ms for 3.0.0 and 0.095 ms for 3.1.0. This isolates scheduling overhead. It does not measure device, full-resolution render or display latency.

## Local streaming delay

The tests generate a visual marker about ten times a second and measure time to the first decoded picture containing each marker. Undelivered markers have no time sample. All tests used Ultra-Low mode.

| Test | Decoded / sent | Median | 95th percentile | Maximum |
| --- | ---: | ---: | ---: | ---: |
| [1080p30 VideoToolbox · congestion, 180 s](benchmarks/3.1.0/h264_videotoolbox-1080p30-congested.json) | 1,729 / 1,739 | 199 ms | 418 ms | 740 ms |
| [720p30 VideoToolbox · slow peer, 45 s](benchmarks/3.1.0/h264_videotoolbox-720p30-slowPeer.json) | 424 / 435 | 251 ms | 269 ms | 281 ms |
| [1080p30 VideoToolbox · steady, 45 s](benchmarks/3.1.0/h264_videotoolbox-1080p30-steady.json) | 425 / 435 | 212 ms | 229 ms | 270 ms |
| [1080p30 x264 · steady, 45 s](benchmarks/3.1.0/libx264-1080p30-steady.json) | 433 / 435 | 158 ms | 190 ms | 204 ms |

The congestion model alternated ten seconds at 110% of nominal capacity with five seconds at 60%. Median delay was 205.3 ms in the first ten seconds and 200.9 ms in the last ten. The slow-peer test limited a second destination to 12% of the nominal stream rate after three seconds and measured the healthy receiver. Steady tests used an unpaced relay.

## Signed download

| Check | Result |
| --- | --- |
| Archive | `StreamShadows-3.1.0-mac-arm64.zip` · 4,392,901 bytes |
| SHA-256 | `9558c5a545c9e1cec3243daaff4eb4f6995fa809d1b50da2bef624d24dc40d4f` |
| Executable SHA-256 | `fa0b98c8dfe62d35631524f171d99f1fb72c57985577d2315d72c1ceffb5446a` |
| Identity | `com.shadowfetch.streamshadows` · Apple Development team `MJ53Q33F9P` · hardened runtime |
| Extracted app | Verified arm64, strict signature, entitlements, icon, Info.plist and executable against the staged build. Both encoder tests passed after extraction. |
| Upgrade | Exercised the updater on disposable copies of 2.8.0 and 3.0.0. Checked the updated bundle and the prior version retained for rollback. Tested a simulated interruption during local replacement. The pre-publication check verified GitHub’s signed 3.0.0 download. |

The ZIP contains only the app. Install FFmpeg separately. This Apple Development build has no notarization ticket and Gatekeeper may block first launch.

### Scope

These results apply to the test Mac. Device permission dialogs, physical cameras, microphones and headphones, a second Mac, and playback on external services were outside the run. Test windows used synthetic studio state. The signed command-line checks skip the main window, saved preferences and Keychain.

The test log included macOS connection warnings for the Contacts persistence service. StreamShadows has no Contacts integration. No test for that service is included.

## Reproduce the checks

See [Development](DEVELOPMENT.md#studio-3-checks) for signing and the upgrade fixtures. Run these checks one at a time on an Apple silicon Mac.

```sh
STREAMSHADOWS_ENDURANCE_SECONDS=720 STREAMSHADOWS_ENDURANCE_SESSION_SECONDS=720 swift test -c release --filter testEnduranceMixedMedia
STREAMSHADOWS_ENDURANCE_SECONDS=180 ./scripts/verify-release-local.sh --extended
STREAMSHADOWS_ENDURANCE_SECONDS=3600 swift test -c release --filter testEnduranceMixedMedia
STREAMSHADOWS_MOTION_BENCHMARK=1 swift test -c release --filter 'testCameraCaptureSchedulingBenchmark|testEnduranceMovingRecording'
./scripts/measure-uplink-latency.sh 1 45 slowPeer h264_videotoolbox 720p30
./scripts/measure-uplink-latency.sh 1 45 steady h264_videotoolbox 1080p30
./scripts/measure-uplink-latency.sh 1 45 steady libx264 1080p30
STREAMSHADOWS_VERIFY_GITHUB_VERSION=3.1.0 swift test -c release --filter testPublicUpdateMatchesApprovedVersion
```
