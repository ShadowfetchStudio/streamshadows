# StreamShadows media QA

[Round 13 · Two local destinations](../.ai-learning/CRUCIBLE_2026-12-17_R13.md) · The fault test passed after 865.1 seconds. All nine recovery checks succeeded, with median recovery of 0.8 s and a worst case of 11.1 s after fault removal. Only one route received throttle, reset, stall and refusal events. The healthy route had zero unexpected restarts and stayed live when the other route gave up after 60.5 s. An intentional session restart set up the one-minute retry window. The healthy receiver had one 105 ms video interval. On the disrupted route, within-segment gaps reached 4.4 s for video and 3.84 s for audio. A successful reconnect cannot restore those intervals. These software-encoded local results do not establish performance on a provider or Wi-Fi link.

[Round 12](../.ai-learning/CRUCIBLE_2026-12-17_R12.md) · A take that replaces an approved recording keeps that file's permissions, ACLs, creation date, Finder tags and other extended attributes again. The software publisher sends capture NV12 straight to x264 with four slice threads, which cut encoder cycles by 9.4% at 720p30 and 14.4% at 1080p60. Late-join audio loss under contention is scheduling pressure: in 4 starved runs every missing sample matched the publisher's stale-block count, and 13 runs at other fixed budgets lost none. The four-thread encoder has not yet run the 600-second loopback. Test real removable media and hot unplug during the final exchange.

[Round 11](../.ai-learning/CRUCIBLE_2026-12-17_R11.md) · If a recording volume cannot atomically exchange files, StreamShadows now saves a separate numbered take and returns its actual location. Sparse late-join audio continuity under contention remains open. Test real removable media and hot unplug during the final exchange.

[Round 10](../.ai-learning/CRUCIBLE_2026-12-17_R10.md) · The recorder swaps a new take into place in one step and returns any file another app saved there after the check. Volumes that cannot swap files, such as exFAT, still use the earlier replacement. A third save during the swap back can still be lost. The new take no longer inherits the prior take’s permissions or tags. Physical uplink congestion and microphone-enabled teardown remain unverified.

[Round 9](../.ai-learning/CRUCIBLE_2026-12-17_R9.md) · The recorder checks for another editor’s changes before replacing an existing take, even when the file size and modification time still match. A change in metadata can also force a retry. Filesystem timestamp precision varies. A concurrent rename after verification can still race replacement. Physical uplink congestion and microphone-enabled teardown remain unverified.

[Round 8](../.ai-learning/CRUCIBLE_2026-12-17_R8.md) · Recording finalization now rejects empty files and nonregular paths before replacing a previous take. A nonempty file is not proof of valid video. Replacement can still race a concurrent rename after the check. Microphone-enabled preview teardown and physical uplink congestion remain untested.

[Round 7](../.ai-learning/CRUCIBLE_2026-12-17_R7.md) · Build 41 separates startup, encoder and send drops in Performance. The five-minute test covered 12 outputs with 9 frames replaced before encoding. The diagnostics identify pressure. They do not prevent dropped frames. Audio-enabled preview teardown still needs a dedicated test device.

[Round 6](../.ai-learning/CRUCIBLE_2026-12-17_R6.md) · All 24 local outputs passed timestamp checks. The software publisher replaced 99 pending frames during the half-hour exercise. Encoder pressure and the earlier audio preview allocation report remain open. Muted slate checks cannot verify microphone teardown or live service behavior.

[Round 5](../.ai-learning/CRUCIBLE_2026-12-16_R5.md) · A muted slate no longer starts the microphone session. Unmuting still enables narration when the microphone is enabled and authorized. Publisher drops and the earlier audio-enabled preview allocation report remain open.

The [round 4 test record](../.ai-learning/CRUCIBLE_2026-12-16_R4.md) covers the staged executable checks, isolated restarts and open limits. GitHub hosting and macOS Gatekeeper acceptance are separate checks.

**StreamShadows 3.6.1 build 39 · source candidate · December 16, 2026.** [Round 4 evidence](../.ai-learning/CRUCIBLE_2026-12-16_R4.md). Public distribution remains blocked. No change to existing release downloads.

Local MP4 and MOV recordings request one-second keyframes. The staging test now requires a decoded frame before stop as well as the 32 KiB and 4.8 s checks. Build scripts now stage the complete Mac app before replacing the previous output in one filesystem operation. A mismatched bundle identifier stops replacement. Workflow tests now use isolated credential stores for stream keys, server addresses and browser sources.

The [Crucible Round 2 certification of December 16, 2026](../.ai-learning/CRUCIBLE_2026-12-16_R2.md) covers the 3.6.1 (build 36) fixes, bounded fault soak, sanitizer runs, accessibility refinements, and release-build checks.

The [Crucible certification of December 16, 2026](../.ai-learning/CRUCIBLE_2026-12-16.md) covers the 3.6.0 code: fault-injection soaks, real-pipeline stress tests, sanitizer runs, the signed build and what still needs a person.

The [3.3.0 review](RELEASE-3.3.0-AUDIT.md) covers the studio layout, interaction and media workloads. See [Development](DEVELOPMENT.md) for release commands.

The [3.1.0 release audit](RELEASE-3.1.0-AUDIT.md) covers native controls, responsive studio layouts, camera and layer editing, recording, replay, media delivery and signed upgrades. See [Studio 3 checks](DEVELOPMENT.md#studio-3-checks) to reproduce the tests.

The [3.0.0 release audit](RELEASE-3.0.0-AUDIT.md) covers the signed build, multi-destination delivery, audio and video timing, interrupted-file recovery and upgrade checks. See [Development](DEVELOPMENT.md#studio-3-checks) to reproduce the local checks.

## Historical results for 1.5.0

The [2.7.1 release audit](RELEASE-2.7.1-AUDIT.md) compares twelve simulated upload slowdowns with 2.7.0 and covers the connection report, signed package and local installation.

The [2.6.1 release audit](RELEASE-2.6.1-AUDIT.md) covers the build-24 local recording clock correction. The [2.6.0 release audit](RELEASE-2.6.0-AUDIT.md) and [59-session endurance measurements](benchmarks/2.6.0/README.md#mixed-media-endurance) cover build 23. Earlier release measurements follow.

December 2, 2026. Tests ran on an Apple M6 Mac mini with 12 CPU cores, 24 GB memory and macOS 27.2.1. The release configuration used Swift 6.4 and FFmpeg/FFprobe 9.0.2. The reference was the 1.4.0 source at `2723acb`. All receiver addresses were loopback, all sources were synthetic and all recordings were temporary.

## Reproduce

Install FFmpeg with x264 and FFprobe, then run from the package root. The extended commands explicitly opt into real-time workloads.

```sh
swift test -c release
STREAMSHADOWS_MOTION_BENCHMARK=1 swift test -c release --filter 'testEnduranceMovingRecording|testMutedOfflineMixerCost'
STREAMSHADOWS_STRESS=1 swift test -c release --filter 'testSoftwarePresetMatrix|testSoftwareDecodedLoopbackLatency'
STREAMSHADOWS_ENDURANCE_SECONDS=3600 swift test -c release --filter testEnduranceMixedMedia
```

The soak runs in one XCTest process and repeatedly starts two encoders, two RTMP receivers and a probe for each finalized output. A 55-second workload rotates through screen, camera and PiP modes with deterministic patterns. It exercises pause, resume, drain, stop, three recording containers and both recording quality settings. Only the current cycle's output files are retained. For longer connected sessions, set `STREAMSHADOWS_ENDURANCE_SESSION_SECONDS` to the desired duration up to one hour. The fixture reserves 2 GiB plus a conservative allowance of 4 MiB per second of planned media before each cycle.

`MEDIA` includes each file's size and decoded track counts. `LOCAL` includes time from session setup to the first receiver file exceeding 1 KiB and the publisher's input-drop counter. `ENDURANCE` includes elapsed monotonic time, aggregate cumulative CPU time for XCTest and its waited-for children, XCTest resident and peak memory, and the largest individual child's peak memory. One fully occupied core corresponds to 100% CPU. The child measure is a maximum for one process. The separate pulse test measures an actual change arriving at the decoder.

## Acceptance budgets

| Measure | Budget for this workload |
| --- | --- |
| Repeated sessions | At least 3,600 seconds elapsed, zero XCTest failures, every expected output decodes as H.264 plus 48 kHz stereo AAC |
| Timing | 95th percentile first receiver bytes under 1 second, 95th percentile decoded A/V duration difference under 100 ms |
| Publisher backpressure | Fewer than 1% dropped input frames over the run relative to one destination's decoded frame count |
| Memory | XCTest peak and largest individual child peak each below 256 MiB, final resident memory within 32 MiB of the post-warmup median |
| CPU | Whole-run CPU below the equivalent of two continuously busy cores |
| Disk | Less than 200 MiB of media per cycle across all three files, temporary media cleaned after each completed cycle |
| Matching input comparison | Both versions decode at least four distinct frames and an audible synthetic tone, with no more than two dropped input frames in eight seconds. A median CPU regression exceeding 20% warrants investigation. |

## Matching input comparison

The recorder received exactly 240 BGRA frames at 1280 × 720 and 400 stereo PCM chunks at 48 kHz through its normal inputs. Eight stripe patterns change at 30 Hz. A 1 kHz tone provides a known audio reference. Tests decoded the output and compared 4 Hz frame samples and the mono tone amplitude. Three sequential trials per version were interleaved across revisions. Local workloads were also active on the same Mac.

| Eight-second recording | 1.4.0 | 1.5.0 candidate |
| --- | ---: | ---: |
| Median elapsed time through finalization | 7.99 s | 7.99 s |
| Median family CPU | 32.3% | 31.1% |
| Median resident memory | 55.5 MiB | 55.7 MiB |
| Output size in each trial | 2,741,371 bytes | 2,741,371 bytes |
| Dropped input frames in each trial | 0 | 0 |
| Distinct images in 32 decoded samples | 23 | 23 |
| Mono tone RMS, signed 16-bit units | 8,480 | 8,480 |

With both offline mixer channels muted, three eight-second samples used a median of 12.01 ms of process CPU on 1.4.0 and 7.19 ms on the candidate. Neither version emitted encoder PCM. This difference covers the mixer timer and the XCTest process during that interval.

## Interpreting the two renderers

The baseline headless compositor produced one distinct image in eight samples taken one second apart. The 1.5.0 Quartz fallback produced eight distinct images from the same source sequence. The hour-long workloads exercise different amounts of encoder work as a result. The matching-input test above isolates the recorder with identical video and audio on both revisions. The endurance workload's mixed audio tracks contain timer-generated silence. Tone amplitude was measured separately.

## One hour of repeated streaming and recording

Both runs passed every assertion. The candidate completed 19 recordings in each of MP4, MKV and MOV and 114 RTMP receiver files. Each cycle decoded one local file and both receivers and removed its files. Session setup, stopping, probes and starting the next cycle count toward wall time. The candidate's first receiver contained 52 minutes 31 seconds across those sessions. It met each budget for the hour-long repeated-session workload.

| Measured over the whole process | 1.4.0 reference | 1.5.0 mixed-session candidate |
| --- | ---: | ---: |
| Wall duration | 3,602.0 s | 3,602.9 s |
| Completed sessions / decoded files | 63 / 189 | 57 / 171 |
| Aggregate test-family CPU | 39.5% | 83.3% |
| XCTest peak / largest child peak | 45.3 / 134.4 MiB | 48.7 / 143.8 MiB |
| Median resident memory after five sessions / final resident memory | 32.3 / 27.9 MiB | 29.9 / 27.4 MiB |
| First media p95 / maximum | 238 / 272 ms | 236 / 246 ms |
| Absolute decoded A/V duration difference p95 / maximum | 54.7 / 64.0 ms | 52.0 / 76.0 ms |
| Publisher input drops / frames decoded at first receiver | 452 / 104,800 (0.43%) | 232 / 94,483 (0.25%) |
| Maximum media in one cycle / cumulative media | 1.30 / 80.37 MiB | 66.43 / 3,485.63 MiB |

The mixed-session candidate included the Quartz, reconnect and audio-processing fixes. The later optimization for X-compatible 1080p60 was separately exercised by the preset matrix. It does not cap the 720p30 workload used here.

## Presets, latency and failures

The software matrix exercised 720p30, 720p60, 1080p30 and 1080p60 with three live destinations and a high-quality local recording. All sixteen files decoded at their expected dimensions and cadence. With X enabled, the shared 1080p60 publisher produced 30 fps for all three destinations while the local recording retained 60 fps. A first pass counted 172 raw publisher input drops in this six-second workload. Selecting the 30 fps cadence before the FIFO reduced that count to four in the final independent run. The eight-pulse software latency test measured a median of 92.3 ms and maximum of 105.9 ms from producer color change to a decoded loopback pixel on the integrated candidate.

An encoder fixture wrote part of a file and exited with a simulated disk-full error. The recorder preserved both the previous take and the staged partial, and surfaced the disk error with the recovery path. A second case used an existing file where a destination directory was required. The recorder rejected the request before creating a staging file and preserved the existing bytes.

## Ten-minute continuous session under contention

One 600-second run held both receivers open while the machine also ran the preset matrix and other endurance jobs. The MP4 contained 600.488 seconds of media. The receivers contained 601.121 and 601.087 seconds, including the recording pause. All three outputs decoded. The publisher counted 363 input drops relative to 18,033 frames at the first receiver, or 2.01%, above the 1% target. Constant-rate encoded frame counts can include repeats when the bounded input queue drops work. The three files occupied 709.5 MiB. Including shutdown and three full decoder probes, the test took 685.25 seconds, consumed 88.2% of one core on average and used 49.6 MiB peak XCTest RSS. The largest child peaked at 143.5 MiB.

## One uninterrupted hour on the integrated candidate

Both loopback receivers stayed connected throughout a single 3,600-second 720p30 session with simultaneous high-quality MP4 recording. All three outputs showed eight different decoded images in each eight-sample window starting at 0, 1,800 and 3,590 seconds. A scan of every packet found zero backward decoding timestamps on all six tracks. The largest video packet interval was 34 ms live and 54.7 ms in the recording. The largest audio packet interval was 22 ms. Live keyframes were never more than two seconds apart. The files totaled 4,250.68 MiB.

The full run passed in 4,046.5 seconds including teardown and complete decoding. The MP4 contained 3,600.555 seconds and 108,016 video frames. Each receiver contained 3,601.130 seconds and 108,033 video frames. The publisher counted 285 input drops (0.26%), and first media arrived in 228 ms. Family CPU averaged 87.1% of one core. XCTest peaked at 52.5 MiB and finished at 19.1 MiB. The largest individual child peaked at 143.1 MiB.

From minute 7.5 through minute 59.5, 53 one-minute samples counted five active processes each. Their summed resident sizes ranged from 214.5 to 294.4 MiB. Shared pages can be counted in multiple processes. XCTest itself used 22.0–30.3 MiB in those samples. The command below reproduces the single-session timing.

```sh
STREAMSHADOWS_ENDURANCE_SECONDS=3600 STREAMSHADOWS_ENDURANCE_SESSION_SECONDS=3600 \
  swift test -c release --filter testEnduranceMixedMedia
```

## Coverage boundaries

Loopback checks establish local encoding, delivery and recovery after a receiver goes away. A real platform account, public delivery, camera or microphone hardware, ScreenCaptureKit permission prompts, Gatekeeper on a clean Mac and a fullscreen game session require separate verification. Check the release audit for the packaged-app and manual session results. Command-line resource samples describe XCTest and media helpers. They cannot establish the interactive app's idle draw, its actual GPU load, or gaming frame time in a simultaneous game session.

## 3.5 regression checks

- On a disposable profile, open ⌘K, search for reconnect and press Return. Verify Broadcast opens without starting a stream. Open Shortcuts, press ⌘F and search for “library rename”. Verify Return appears and clearing restores all groups. Check the immediate global stop warning with preflight on and off.
- In Library, select a finished file and press Return, then cancel. Verify Space previews it. Repeat on an interrupted take and check both actions are unavailable. Deny access to a test folder. A refresh must succeed before the scan failure disappears.
- Run `scripts/benchmark-library.sh` with tag v3.4.0 available. Compare three optimized runs of eight incremental searches across 5,000 synthetic files. Expect 26,233 cumulative matches each time. Measure locally without a wall-clock assertion in CI.
- Run MixerMeterTests, MediaQuitTests, SettingsDiscoveryTests and WorkflowTests. Exercise interrupted saves with synthetic stores only. Confirm URLs containing login fields cannot produce a publishing endpoint.
- Inspect the macOS accessibility tree as you change the Quick Actions query from empty to “settings”. The first row should identify General Settings. Press Down and verify the selected command is Broadcast Settings. The old index-based identity left the Preflight label attached to the first row.

### Late receiver readiness

Run `swift test -c release --filter testSoftwareMultistream` to include the established-socket regression. The test reads the start of the local server’s RTMP handshake before checking readiness a second time. The production pipeline still has to deliver playable media through both destinations.
