# StreamShadows 2.6.1 release audit

Build 24 targets Apple silicon and macOS 14 or later. Its scope is the audio clock for local recordings.

## Recorder clock reproduction

A controlled 48 kHz tone passed through the production mixer and local recorder. A delayed mixer callback delivered several audio blocks close together. The mixer retained the capture time of each block, but build 23 assigned each block the time it entered the recorder. A 20 ms interval of genuine silence occupied 84 ms in the decoded take.

The correction passes the mixer's capture time to the recorder. In this reproduction, only the timestamps of the PCM blocks change. At the start of a take or after Resume, a block that straddles the boundary contributes only its active samples. The tests compare decoded silence and tone pitch separately, then check recording pause, resume and immediate restart.

## Build 24 verification

With no source audio missing, a 52 ms callback delay produced 52 ms of unwanted quiet on build 23. A 55 ms delay produced 58 ms. Build 24 retained timestamps 1,320, 1,340 and 1,360 ms for the three delivered blocks. It recorded a continuous 1 kHz tone in both cases, with zero unintended quiet. In a separate trial with one missing 20 ms source slot, preserving the capture timestamps reduced recorded silence from 84 ms to the original 20 ms.

Start, resume and repeated-take tests inspected the written PCM. A block straddling Resume by 10 ms retained exactly 480 of 960 stereo frames. Audio from paused intervals and the previous take was discarded. An unchanged caller can still supply PCM without timestamps. Reverting only the new timestamp selection made both regressions fail, including 50 ms of unintended quiet in a 400 ms measured interval.

A clean release build on the M6 with Xcode 27.1, macOS 27.2.1 and FFmpeg 9.0.2 reported 129 tests, four opt-in skips and zero failures in 373.56 seconds. The separate image run regenerated six studio images matching the committed pixels. The same-instance congestion and restart check passed in 54.96 seconds. The two-output second session decoded 145/155 markers with zero shared drops. GitHub passed the unit and workflow tests, software media checks including recorder start/resume boundaries, and release archive verification for production revision `cea1a56`. [Hosted production checks](https://github.com/ShadowfetchStudio/streamshadows/actions/runs/47856775391)

## Latency on build 24

These release-mode runs measured synthetic source changes to decoded receiver markers over loopback. A missing marker has no latency sample. The baseline and workload definitions are in the [2.6.0 benchmark report](benchmarks/2.6.0/README.md). Measurements on the M6 shared the machine with other verification work.

| Workload | 2.5.2 p95 | 2.6.1 p95 | Received on 2.6.1 |
| --- | ---: | ---: | --- |
| 720p30, healthy receiver beside a throttled peer | 1,515 ms | 215 ms | 280/290 markers, zero shared video drops |
| 1080p30, one congested destination | 406 ms | 463 ms | 424/435 markers |
| 1080p30, one steady destination, median of three runs | 113 ms | 199 ms | 281/291, 281/291 and 276/286 markers |
| 720p30, steady software x264 | — | 162 ms | 288/290 markers, zero shared video drops |

The two-output baseline decoded 74/290 markers and dropped 683 shared video frames. Single-output p95 remained within its 400 ms steady and 2,000 ms congested targets. The steady and congested 1080p30 runs were slower than the baseline. [Build 24 measurement files](benchmarks/2.6.1/)

## Signed package and local installation

The Apple Development–signed ZIP contains build 24 of `com.shadowfetch.streamshadows`. Its size is 3,313,644 bytes and its SHA-256 is `405b2213e4ee4672d8b82c2efec4575dff7cdfbecca2e5cdafcdaa2565bed8a6`. Team, entitlements and deployment minimum match the previous installation. FFmpeg remains a separate operator-supplied executable. The release has no notarization ticket.

Outside the build directory, the unpacked studio recorded the generated ScreenCaptureKit window with VideoToolbox and finalized a 4.600-second MKV with 138 H.264 video frames and 214 AAC frames. The normal installer check then compared the signed bundles and swapped the verified copy into Applications. The installed executable matched the archive byte for byte.

The installed app simultaneously recorded and sent the generated window to an isolated 720p30 x264 receiver. During a deliberate 1.502-second interruption to this test session, the receiver observed a 1.518-second video gap and a 1.461-second audio gap. It decoded 62 pictures in the following two seconds. The ending A/V timestamps differed by 33 ms. The receiver decoded 371 H.264 video frames and 586 AAC frames in 13.884 seconds. Recording pause and resume produced a 12.300-second MKV with 369 video and 575 AAC frames. Both audio tracks decoded at 48 kHz.

The fixture credential was removed. A normal relaunch restored YouTube, single-window capture and 1080p30 VideoToolbox. The studio reported its screen, camera and microphone grants. The private `dist/rollback-before-2.6/` backup retains the original 2.5.2 app and its pre-migration preferences. [Recovery instructions](DEVELOPMENT.md#upgrade-and-rollback)

## Mixed-media endurance on build 24

On the M6, one test process ran for 3,603.30 seconds (60.05 minutes), repeating 59 sessions. Each session streamed the changing synthetic screen, camera and PiP composition to two local RTMP receivers using 720p30 x264. It simultaneously recorded, paused and resumed a local take. Sessions rotated MP4, MKV and MOV and alternated recording quality. The mixer supplied its actual capture-slot timestamps to both outputs.

All 177 recording and receiver files decoded with H.264 and 48 kHz AAC, totaling 259,085 pictures and 458,352 decoded AAC frames across all files. The first receiver file exceeded 1 KiB in 115 ms p95 from fixture initialization. The publisher reported 326 input video drops across the sessions. Process-family CPU averaged 131.7% of one core, including encoder shutdown and decoder checks. The test process measured 117.9 MiB after the first session, 168.8 MiB after the last and 180.8 MiB at peak. The largest child process peaked at 111.5 MiB. [Per-session measurements](benchmarks/2.6.1/mixed-media-endurance.json)

Reproduce the workload with `STREAMSHADOWS_ENDURANCE_SECONDS=3600 swift test -c release --filter testEnduranceMixedMedia`. These tests exercise the local publisher and recorder. Public platform buffering, headphone playback quality, a physical camera and a macOS 14 runtime remain unmeasured.

## Interpreting the XCTest memory measurements

The hour-long workload used the original test harness. It held autoreleased FFprobe JSON buffers and file descriptors between sessions. In a separate 24-cycle control with prerecorded media and no studio objects, the same three verification probes added 0.875 MiB of process footprint and 0.825 MiB of live allocations per cycle between cycles 2 and 24. Open descriptors increased from 17 to 83. Draining the autorelease pool after each session reduced the corresponding increases to 0.008 MiB and less than 0.001 MiB and kept descriptors at seven.

The corrected harness, on the same application sources, completed ten simultaneous stream-and-record sessions in 61.68 seconds. All 30 outputs decoded with audio and video. It had 15 descriptors after every session. A separate twelve-restart check confirmed deallocation of all 48 tracked recorder, streamer, compositor and mixer instances. The test process's resident size includes media verification and allocator caching.

## Build 23 reference

The 2.6.0 audit covers the studio, capture permissions and live publisher. Its hour-long workload completed 59 stream-and-record sessions in 3,602.28 seconds and decoded all 177 files. These figures apply to build 23. [Release audit](RELEASE-2.6.0-AUDIT.md) · [Endurance data](benchmarks/2.6.0/README.md#mixed-media-endurance)

Build 23 studio images show the default layout and the minimum-width studio during a live broadcast with a paused recording. [Studio](images/studio-dark.png) · [Compact live session](images/studio-compact.png) · [Permission recovery](images/studio-setup.png)
