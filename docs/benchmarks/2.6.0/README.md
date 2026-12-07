# RTMP publisher measurements

These release-mode runs used an Apple M6, FFmpeg 9.0.2, the native H.264 encoder, Ultra-low mode and synthetic content on loopback. Each marker changes roughly every 100 ms. Latency starts when the source changes and ends when a local FFmpeg receiver decodes that marker. A missing marker has no latency sample, so compare the decoded fraction alongside p95.

The baseline uses the production sources from `0e33062` (2.5.2, build 22). Both revisions use the same receiver, source, destination limits and network profiles. The two-output fixture was added to the baseline test target for this comparison. JSON records are under [baseline-2.5.2](baseline-2.5.2/) and [release-2.6.0](release-2.6.0/).

| Profile | Workload | Acceptance target |
| --- | --- | --- |
| `slowPeer` | Two 720p30 destinations for 30 seconds. Measure the healthy receiver while limiting its peer to 12% of the configured rate after three seconds. | Decode over 80% of source markers on the healthy receiver, p95 below 400 ms. |
| `congested` | One 1080p30 destination for 45 seconds. Alternate ten seconds at 110% capacity with five seconds at 60%. | p95 below 2,000 ms and final window median below 1,500 ms. |
| `steady` | One 1080p30 destination for 30 seconds over an unpaced relay. | p95 below 400 ms. |

| Measurement | 2.5.2 | 2.6.0 |
| --- | ---: | ---: |
| Healthy destination with slow peer, p95 | 1,515 ms | 214 ms |
| Healthy destination with slow peer, maximum | 2,659 ms | 248 ms |
| Healthy destination with slow peer, decoded markers | 74 / 290 | 278 / 288 |
| Healthy destination with slow peer, shared video drops | 683 | 1 |
| Healthy destination with slow peer, received rate | 690 kbps | 2,989 kbps |
| Single congested destination, p95 | 406 ms | 454 ms |
| Single steady destination, median of three run p95 values | 113 ms | 154 ms |

For the steady profile the three 2.5.2 p95 measurements were 113.5, 180.3 and 112.9 ms. The three release values were 154.4, 112.2 and 166.8 ms. All six passed the 400 ms target. The repeats alternated releases in baseline, candidate, candidate, baseline order. Other verification workloads shared the host. The performance gain was specific to the healthy receiver in the two-destination workload.

The shipping source (`5244ce1`) repeated the healthy-destination test with 280/290 decoded markers, 181 ms p95, 207 ms maximum and zero shared video drops. Software x264 on a single steady 720p30 loopback destination decoded 288/290 markers with 167 ms p95. [Final hardware run](release-2.6.0/final-720p30-slowPeer.json) · [Final software run](release-2.6.0/final-720p30-software-steady.json)

The release's same-instance restart fixture also passed in 57.2 seconds. During the 38-second single-output phase the encoder stepped from 3,000 to 1,470 kbps under congestion and recovered to 1,945 kbps. The final window median was 110 ms. On the next 16-second two-output session the encoder started at 3,000 kbps, the healthy receiver decoded 145 of 155 markers at 204 ms p95, and the shared publisher dropped zero video frames.

Run the profiles with the release helper. The restart check runs two successive sessions on the same publisher, including a six-second capacity reduction followed by a clear connection.

```sh
./scripts/measure-uplink-latency.sh 1 30 slowPeer h264_videotoolbox 720p30
./scripts/measure-uplink-latency.sh 1 45 congested h264_videotoolbox 1080p30
./scripts/measure-uplink-latency.sh 1 30 steady h264_videotoolbox 1080p30
STREAMSHADOWS_UPLINK_RESTART=1 swift test -c release --filter UplinkLatencyTests.testPublisherRestartAfterCongestion
```

FFmpeg gives each tee destination an independent FIFO. A full TCP send buffer on one output previously added to the age of every queued packet before fan-out. At 720p30 that buffer alone can exhaust the 500 ms shared budget. The publisher now charges TCP backlog to the single-destination path. Multistream still drops stale packets at the shared handoff, and each output FIFO handles its own downstream congestion. [FFmpeg tee and FIFO muxers](https://ffmpeg.org/ffmpeg-formats.html#tee)

## Payload lifetime

A release-optimized queue fixture pushed and immediately drained a 25,000-byte video packet every fifth tick and a 3,840-byte audio packet every third tick on a 150 Hz synthetic clock. Across 1,500 ticks (800 packets), allocation and deallocation counters measured a maximum of 3,014,400 payload bytes still retained by the empty 2.5.2 queue. The final sample retained 344,120 bytes. In 2.6.0 both values were zero. These counts measure payload ownership. The allocator may cache freed pages. The accompanying `testDrainedQueueReleasesPayloadBeforeNextPush` checks release via a real data deallocator.

## Mixed-media endurance

The release completed 59 stream-and-record sessions in 3,602.28 seconds (60.04 minutes) in one test process. Each session sent generated screen and camera frames with changing PiP settings to two 720p30 x264 loopback receivers. Local recording alternated quality and rotated MP4, MKV and MOV, with a pause and resume in every session. FFprobe decoded H.264 and AAC in all 177 outputs, totaling 261,950 video frames and 456,639 decoded audio frames across all files.

Time from fixture initialization until the first receiver file exceeded 1 KiB was 209 ms p95. The publisher reported 286 dropped input frames. Process-family CPU averaged 118.0% of one core including encoder teardown and file verification. The test process started the first post-session measurement at 82.4 MiB RSS, ended at 126.3 MiB and peaked at 136.2 MiB. The largest child peaked at 102.8 MiB. [Per-session media and resource measurements](release-2.6.0/mixed-media-endurance.json)

The hour used the receiver that remuxes both tracks. The later byte-preserving receiver was checked against an installed-app capture, the full release suite and a separate endurance sample. First-file-byte measurements include receiver startup and differ from the source-marker decode latency above.

```sh
STREAMSHADOWS_ENDURANCE_SECONDS=3600 swift test -c release --filter testEnduranceMixedMedia
```
