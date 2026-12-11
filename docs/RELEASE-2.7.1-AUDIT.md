# StreamShadows 2.7.1 verification

December 11, 2026 · Build 26 · Apple M6 · macOS 27.2.1 · Swift 6.4 · FFmpeg and ffprobe 9.0.2

## Repeated Wi-Fi slowdowns

The goal was to reduce repeated bitrate changes while keeping the live queue bounded and allowing a return to the configured target. In 2.7.0 the controller raised the bitrate past 4 Mbps three times after an initial fall to 3.375 Mbps. Each climb ended in another reduction. A separate code review found that an emergency reduction after queued video expired skipped the normal pacing adjustment.

For one VideoToolbox destination, the controller now remembers a recently overloaded rate. After failed increases or closely spaced cuts ending in moderate pressure, it holds back increases above 85% of that rate for 90 seconds from the cut. It then tries a smaller 5% step. Video may look softer for longer when upload capacity returns quickly. Emergency cuts use the same pacing adjustment as other reductions. [Controller details and reproduction](DEVELOPMENT.md#repeated-congestion)

One 180-second run per version used 1080p30, Ultra-Low latency, a 6,000 kbps starting video target and a loopback RTMP receiver. The simulated link repeated ten seconds at 110% of the configured stream rate and five seconds at 60%, twelve times.

| Local measurement | 2.7.0 | 2.7.1 |
| --- | ---: | ---: |
| Target changes after startup | 14 | 7 |
| Average received bitrate | 3,541 kbps | 3,731 kbps |
| Video frames dropped by publisher | 1 | 3 |
| Decoded markers / sent | 1,720 / 1,732 | 1,729 / 1,739 |
| Median delay before first dip | 399 ms | 199 ms |
| Median / 95th percentile decoded delay | 394 / 617 ms | 192 / 421 ms |
| Maximum decoded delay | 951 ms | 845 ms |
| Most video received in one second | 1.334 s | 1.327 s |
| Maximum media lead | 630 ms | 694 ms |
| Maximum video PTS and DTS difference | 0 ms | 0 ms |

The new run had half as many target changes. Delay already differed by 200 ms before throttling, so the contribution of the controller to the overall delay difference is uncertain. The busiest second was similar in both runs. A separate 38-second 720p30 recovery test reached 1.665 seconds of video in one second and ended with 173 ms median delay in its final ten seconds. Restarting that publisher with a second, slow destination gave the healthy receiver 252 ms p95 delay and zero publisher drops over 16 seconds.

YouTube ingest, viewer latency and the actual Wi-Fi path require a live observation. If the warning recurs, use **Connection → Copy report** at the time of the warning and note the time shown by YouTube Studio. **Output → Last stream** retains the final readings until the next manual start or exit.

## Coverage and evidence

| Area | Checks and results |
| --- | --- |
| Capture, compositor and audio | Window selection, stale sources, display identity, frame scheduling, pixel formats, audio timing, gain and mixer restoration passed. Both packaged runs captured a generated window with mic and desktop audio disabled. Physical camera, microphone and permission revocation remain unverified. |
| Live writer, encoder and reconnect | Tests cover delayed congestion, repeated cuts, emergency response during a hold, full target recovery, queued media expiry, slow destinations and reconnect cancellation. The first target after a reconnect starts a new comparison while session counts persist. |
| Studio and inspector | Checked [standard](images/studio-output.png), [compact](images/studio-compact.png) and [congested](images/studio-uplink-limited.png) dark layouts and the installed light interface. Verified the live and stopped diagnostics, target labels, copy action and confirmation. Full VoiceOver navigation remains unverified. |
| Destinations and privacy | Tests cover profile limits, custom RTMP, private server migration and failed credential writes. The clipboard report formats selected numbers only. A test supplies a dummy URL and key in FFmpeg text and checks for disclosure. Removed the temporary loopback credential after testing. |
| Recording and file handling | Tests exercised simultaneous recording, pause, resume, storage failure, destination collisions, interrupted starts and preservation of existing takes. The installed app produced a 15.43-second MKV with 463 video packets during a hardware stream. |
| Package and installation | Verified the unpacked software stream (15.91 s, 474 video packets) and installed hardware stream (39.91 s, 1,197 video packets). FFprobe found strictly increasing decode times on both tracks of all three files. FFmpeg decoded each file with `-xerror` and the source time base. Verified signature, bundle identity, entitlements, executable digest and normal relaunch. |

## Reproduction and release

```sh
STREAMSHADOWS_UPLINK_RESTART=1 swift test -c release
UPDATE_STUDIO_IMAGES=1 swift test -c release --filter 'LiveSendQueueTests|WorkflowTests|StudioSnapshotTests'
STREAMSHADOWS_UPLINK_MODE=ultra_low STREAMSHADOWS_UPLINK_VERBOSE=1 ./scripts/measure-uplink-latency.sh 1 180 congested h264_videotoolbox 1080p30
STREAMSHADOWS_STRESS=1 STREAMSHADOWS_MOTION_BENCHMARK=1 STREAMSHADOWS_ENDURANCE_SECONDS=45 STREAMSHADOWS_ENDURANCE_SESSION_SECONDS=14 swift test -c release --filter 'test(CameraCaptureSchedulingBenchmark|DecodedLoopbackLatency|EnduranceMixedMedia|EnduranceMovingRecording|ExtendedMatrix|MutedOfflineMixerCost|SoftwareDecodedLoopbackLatency|SoftwarePresetMatrix)'
./scripts/build-app.sh release
./scripts/package-release.sh v2.7.1
```

All 141 distinct tests passed across runs. The main run took 197.65 seconds with 131 passes and ten opt-in skips. The targeted 50-test run included the screenshot check. The congestion benchmark passed separately. The other eight opt-in tests passed in 293.28 seconds, including the hardware and software preset matrices, four local receivers, moving patterns, muted mixer and decoded latency.

Three mixed-media sessions took 47.92 seconds including finalization. XCTest resident memory measured 108.1, 121.9 and 122.0 MiB after each cycle. The largest child peak reached 93.7 MiB and average aggregate CPU used 73% of one core. The longest continuous congestion test in this release ran for three minutes. For longer-term behavior, the [hour-long mixed workload](benchmarks/2.6.0/README.md#mixed-media-endurance) covers an earlier release.

The package uses system frameworks and an externally installed FFmpeg. The pacing change fits the existing VideoToolbox encoder and macOS 14 deployment target. SwiftPM has no third-party libraries to upgrade. The verification Mac used Apple Development signing without notarization. Additional OS versions, sleep/wake and a fresh Mac installation remain unverified.

The upgrade from 2.7.0 used a verified backup of the app and its preferences. The only observed preference change after testing was the main window frame. Recovery state lives in memory. To roll back, quit the app and restore the previous signed bundle. Use the saved preferences only if settings also need restoration. [Release and checksums](https://github.com/ShadowfetchStudio/streamshadows/releases/tag/v2.7.1) · [Build and media checks](https://github.com/ShadowfetchStudio/streamshadows/actions/workflows/macos.yml)
