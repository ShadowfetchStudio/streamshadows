# StreamShadows 1.5.0 media QA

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

## Presets, latency and failures

The software matrix exercised 720p30, 720p60, 1080p30 and 1080p60 with three live destinations and a high-quality local recording. All sixteen files decoded at their expected dimensions and cadence. With X enabled, the shared 1080p60 publisher produced 30 fps for all three destinations while the local recording retained 60 fps. The eight-pulse software latency test measured a median of 89.5 ms and maximum of 99.5 ms from producer color change to a decoded loopback pixel.

An encoder fixture wrote part of a file and exited with a simulated disk-full error. The recorder preserved both the previous take and the staged partial, and surfaced the disk error with the recovery path. A second case used an existing file where a destination directory was required. The recorder rejected the request before creating a staging file and preserved the existing bytes.

## Coverage boundaries

Loopback checks establish local encoding, delivery and recovery after a receiver goes away. A real platform account, public delivery, camera or microphone hardware, ScreenCaptureKit permission prompts, Gatekeeper on a clean Mac and a fullscreen game session require separate verification. Check the release audit for the packaged-app and manual session results. Command-line resource samples describe XCTest and media helpers. They cannot establish the interactive app's idle draw, its actual GPU load, or gaming frame time in a simultaneous game session.
