# StreamShadows media QA

## 2.1.0 publisher latency

On the Apple Silicon Mac, a paced reader accepted 15 frames per second from the 720p30 publisher's video FIFO. The compositor and audio mixer continued at their normal rates. A real FFmpeg encoder sent H.264 and stereo AAC over loopback RTMP. A second FFmpeg process decoded the video and reported each black-to-white or white-to-black transition. Timestamps use a monotonic clock.

Each pressure trial measured eight changes 1.217 seconds apart, released the reader while the same stream remained connected, waited one second, then measured four more changes 617 ms apart. Each trial also ran an independent unthrottled 720p30 stream with eight changes. Three alternating pairs compared unmodified 2.0.0 production source at `ccf8075` with the integrated 2.1.0 publisher, including its latest-frame queue, timestamped PCM and video timestamps assigned at input. Both used the same fixture. Each summary cell shows the median of the three run medians.

| Local software H.264 workload | 2.0.0 | 2.1.0 |
| --- | ---: | ---: |
| Reader limited to 15 fps | 534.45 ms | 197.03 ms |
| Same stream after restoring full read speed | 201.97 ms | 165.63 ms |
| Independent run without the relay | 87.39 ms | 91.55 ms |

Under pressure, the median decreased **63.1%**. The three pairs measured 534.45 to 197.03 ms, 569.85 to 186.56 ms, 493.32 to 206.59 ms. All 24 loaded transitions per version arrived. The slowest individual change was 600.48 ms before and 224.98 ms after. Loaded input drop counts were 148/148/148 for 2.0.0 and 149/149/148 for 2.1.0. During recovery they were 0/0/0 and 0/0/0, respectively. These figures measure local delivery using synthetic video. The [YouTube workflow](YOUTUBE.md) describes measuring playback on a viewer's device.

### Native Apple hardware encoder

A signed native XCTest host ran three alternating baseline/candidate pairs on the connected Apple Silicon Mac. Both signed test bundles contained the same Python relay. Each trial used VideoToolbox H.264 with the standard constant-bitrate settings. The candidate used the publisher source at `f53b6d7`, including timestamped live audio and video timestamps assigned at input.

| Trial | 2.0.0 under pressure | 2.1.0 under pressure | 2.0.0 after recovery | 2.1.0 after recovery | 2.0.0 steady | 2.1.0 steady |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 574.45 ms | 252.93 ms | 204.43 ms | 237.82 ms | 188.64 ms | 221.21 ms |
| 2 | 579.73 ms | 261.11 ms | 209.06 ms | 200.24 ms | 288.44 ms | 225.37 ms |
| 3 | 568.44 ms | 272.54 ms | 232.84 ms | 211.30 ms | 191.44 ms | 248.58 ms |
| Median of trial medians | **574.45 ms** | **261.11 ms** | **209.06 ms** | **211.30 ms** | **191.44 ms** | **225.37 ms** |

Hardware capture-to-decoded latency decreased **54.5% under the controlled bottleneck**. The slowest individual loaded change was 602.36 ms on 2.0.0 and 303.84 ms on 2.1.0. Loaded input drops were 147/149/146 on 2.0.0 and 149/148/149 on 2.1.0. Both versions recorded zero additional drops in all recovery phases. The unthrottled hardware median increased by 33.93 ms. Each version delivered all 24 loaded pulses, 12 recovery pulses and 24 steady pulses. Source footage, encoding and receiving stayed on the Mac.

Run these commands on an Apple Silicon Mac with Python 3, FFmpeg and FFprobe. VideoToolbox tests require access to the native encoder.

```sh
STREAMSHADOWS_STRESS=1 swift test -c release --filter testSoftwareDecoded
STREAMSHADOWS_STRESS=1 swift test -c release --filter 'testHardwareDecodedLatencyUnderBackpressureAndRecovery|testDecodedLoopbackLatency'
```

A separate test, `PublisherIntegrationTests/testSoftwareMultistreamRecoversAfterReceiverDisconnects`, verifies audio synchronization after an encoder stall. It interrupts one synthetic RTMP receiver, suspends the publisher for 1.8 seconds, resumes it and emits a simultaneous white flash and 1 kHz tone. Before timestamping live PCM, one run dropped 63 audio callbacks and ended with track-length differences of 1.708 seconds on the continuously connected receiver and 1.749 seconds on the recovered receiver. With timestamped PCM, two runs placed the decoded flash and tone 38.6 ms and 72.0 ms apart on the healthy feed, within the 250 ms regression budget. Track lengths and flash-to-tone offsets measure different properties.

`PublisherIntegrationTests/testSoftwareMultistreamRecoversWhenReceiverStartsLate` adds a video filter running at 90% of real time while the second RTMP receiver joins the live stream. Both receivers decode a flash and tone. With the audio fix alone, their marker offsets were 545 ms and 539 ms. Assigning video timestamps before the filter reduced them to 45 ms and 39 ms.

The test-only relay ships in `Tests/Fixtures/pace-video-input.py`. To reproduce the prior source measurement, use a separate checkout of `ccf8075`, copy that fixture and the latency test methods from the candidate (including the shared `verifyDecodedLoopbackLatency` implementation), and build in release mode. The new regression guard can fail against the old publisher after printing the observed timings. For a hardware comparison, run on the same unlocked Mac with the same FFmpeg binary and no other encoder job. Use the same workload and report per-run medians, input drops and recovery.

## 1.5.0 media QA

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
