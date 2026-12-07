# StreamShadows 2.6.1 release audit

Build 24 targets Apple silicon and macOS 14 or later. Its scope is the audio clock for local recordings.

## Recorder clock reproduction

A controlled 48 kHz tone passed through the production mixer and local recorder. A delayed mixer callback delivered several audio blocks close together. The mixer retained the capture time of each block, but build 23 assigned each block the time it entered the recorder. A 20 ms interval of genuine silence occupied 84 ms in the decoded take.

The correction passes the mixer's capture time to the recorder. In this reproduction, only the timestamps of the PCM blocks change. At the start of a take or after Resume, a block that straddles the boundary contributes only its active samples. Verification should compare the decoded silence and surrounding tone with the mixer's output, and exercise recording pause and resume.

## Build 24 verification

The recorder reproduction above describes build 23. Build 24 measurement, release-suite results, package signature and checksum, installation checks and GitHub publication are pending verification.

## Build 23 reference

The 2.6.0 audit covers the studio, capture permissions and live publisher. Its hour-long workload completed 59 stream-and-record sessions in 3,602.28 seconds and decoded all 177 files. These figures apply to build 23. [Release audit](RELEASE-2.6.0-AUDIT.md) · [Endurance data](benchmarks/2.6.0/README.md#mixed-media-endurance)

Build 23 studio images show the default layout and the minimum-width studio during a live broadcast with a paused recording. [Studio](images/studio-dark.png) · [Compact live session](images/studio-compact.png) · [Permission recovery](images/studio-setup.png)
