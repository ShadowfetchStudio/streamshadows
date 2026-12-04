# StreamShadows 2.2.0 Release Audit (Apple Silicon)

**Date**: December 3, 2026  
**Version**: 2.2.0 (build 17)  
**Target Platform**: Apple silicon (`arm64`), macOS 14.0+  
**Test Hardware**: Apple M6 Mac mini, 24 GB RAM, macOS 27.2.1, Xcode 27.1 (Swift 6.4), FFmpeg/FFprobe 9.0.2  
**Baseline**: `v2.0.0` (build 14, commit `ccf8075`)

---

## 1. Executive Summary

StreamShadows 2.2.0 addresses live YouTube streaming latency on Apple silicon by replacing the FFmpeg `h264_videotoolbox` raw-pipe encoding path with an in-process native Apple Silicon `VideoToolboxEncoder` (`VTCompressionSession`) streaming into a zero-probe single-pipe Matroska (`V_MPEG4/ISO/AVC` + 48 kHz PCM) FFmpeg remuxer (`-c:v copy`), paired with phase-locked compositor frame dispatch, a 1-slot drop-oldest video mailbox, `-tcp_nodelay 1`, and selectable **Ultra-Low (1s keyframes)** / **Balanced (2s keyframes)** latency modes.

### Measured Latency & Throughput (720p30 Loopback, Apple M6)

| Metric | Baseline (`v2.0.0`) | Release (`v2.2.0`) | Improvement |
| --- | ---: | ---: | ---: |
| Apple VideoToolbox capture-to-decoded-pixel (median) | 193.50 ms | **92.72 ms** (92.7–99.3 ms) | **-52.1%** |
| Apple VideoToolbox capture-to-decoded-pixel (max) | 204.22 ms | **101.83 ms** (101.8–110.9 ms) | **-50.1%** |
| Software x264 capture-to-decoded-pixel (median) | 95.57 ms | **83.25 ms** | **-12.9%** |
| Software x264 capture-to-decoded-pixel (max) | 106.03 ms | **94.00 ms** | **-11.3%** |
| First media bytes on RTMP (hardware multistream) | 255 ms | **104–106 ms** | **-58.8%** |
| First media bytes on RTMP (software simultaneous) | 260 ms | **158 ms** | **-39.2%** |
| Hardware VideoToolbox per-frame encode time | — | **3.08 ms** median | In-process `VTCompressionSession` |
| Hardware CBR on static low-motion gameplay (target 3,000 kbps) | 2,742 kbps (0 drops) | **2,737–2,849 kbps** (0 drops) | Maintained true CBR |
| Software x264 CBR on static low-motion gameplay (target 3,000 kbps) | 2,886 kbps (0 drops) | **2,946 kbps** (0 drops) | Maintained true CBR |

> **Measurement boundary**: All latency figures are measured locally from synthetic capture frame change to decoded loopback pixel on the same Apple M6 Mac. End-to-end YouTube viewer glass-to-glass delay additionally depends on uplink routing, YouTube Live Control Room latency setting (**Ultra-low latency** recommended to pair with StreamShadows' 1s keyframe cadence), and viewer player buffering.

---

## 2. Component & Workflow Coverage Matrix

| Component / Workflow | Status | Verification Evidence |
| --- | --- | --- |
| `VideoToolboxEncoder` (`VTCompressionSession`, AVCC + `avcC`, CBR, Baseline/High) | Verified | `testNativeVideoToolboxEncoderProducesAVCCKeyframeAndHeader`, `testDecodedLoopbackLatency`, `testHardwareGameplayLowMotionBitrateStaysConstant`, `testTransientMultistreamDisconnectRecovers`, `testLateMultistreamReceiverJoinsRunningBroadcast` |
| `TimestampedCapture` (Matroska `V_MPEG4/ISO/AVC` + `A_PCM/INT/LIT`, keyframe flags) | Verified | `testStreamLatencyModesAndMatroskaH264Header`, `testRecordingClockAfterVideoGapAndPause`, all hardware loopback tests |
| `RTMPStreamer` (1-slot latest-frame mailbox, `TCP_NODELAY`, `max_interleave_delta`, +21 ms AAC priming offset, `tee` recovery, live `pipelineLatencyMs`) | Verified | `testFFmpegSingleAndMultiDestinationArgumentsAndTeeEscaping`, `testHardwareAndSoftwareCBRArgumentsAndBuffering`, `testPublisherKeepsSpecificFailureAndClearsItForNextSession`, `testActiveEncodersRejectASecondStart`, multistream disconnect/recovery tests |
| `FrameCompositor` (phase-locked fresh capture dispatch, zero-GPU direct BGRA path, PiP, Quartz fallback) | Verified | `CapturePipelineTests` (10/10), `testDecodedLoopbackLatency`, `testEnduranceMixedMedia` |
| `CaptureManager` (`ScreenCaptureKit` `queueDepth = 3`, display/window reconciliation, camera/mic hot-plug) | Verified (unit) / Manual hardware | `WorkflowTests` window/display reconciliation, `CapturePipelineTests` device restart; physical ScreenCaptureKit/camera/mic prompts require interactive macOS session |
| `AudioMixer` & `MicMonitorEngine` (48 kHz resampling, noise gate, lip-sync delay, auto-ducking, headphone monitor) | Verified | `AudioTimingTests` (2/2), `CapturePipelineTests` mute/source-switch tests, `StreamShadowsTests` ducking/limiter/resampler tests |
| `LocalRecorder` (MP4/MKV/MOV, high-quality mode, pause/resume, disk-space check, atomic replace) | Verified | `testHighQualityRecordingWithoutStream`, `testHighQualityRetainsMoreDetailOnTheSameFrames`, `testRecordingClockAfterVideoGapAndPause`, `testStartupFailureProtectsPreviousTake`, `testDiskFullEncoderExitPreservesPartialAndPreviousTake` |
| `KeychainStore` & secret redaction | Verified | `testSecretRedactionInLogs`, `testPublisherKeepsSpecificFailureAndClearsItForNextSession`, `StreamViewModel.appendLog` redaction, auto-hide revealed keys on `isEncodingActive` |
| UI (`ContentView`, `InspectorSidebar`, `AudioMixerPanel`, `StreamShadowsApp`) | Verified | Visual inspection of regenerated `studio-dark.png`, `studio-output.png`, and `studio-light.png` via `StudioSnapshotTests`; packaged app launch check |
| Endurance / soak (60s mixed media: 2 live RTMP targets + simultaneous MP4 recording + pause/resume + mode/PiP rotation) | Verified | `testEnduranceMixedMedia`: 63.19s elapsed, 0 failures, 68.9 MiB XCTest RSS, 93.6 MiB max child peak, 0.200s first media byte |
| Packaged release & local install | Verified | Signed `arm64` bundle (`com.shadowfetch.streamshadows`, Team `MJ53Q33F9P`), `codesign --verify --deep --strict`, ZIP + SHA-256 verified, installed and running at `/Applications/StreamShadows.app` |
| External live YouTube/Twitch/X ingest & Gatekeeper notarization | External boundary | Not executed against live third-party broadcast channels; signed with Apple Development identity (no Developer ID notarization ticket) |

---

## 3. Security Review Summary

- **Revealed stream keys during local recording (Fixed)**: `InspectorSidebar` previously cleared `revealedKeys` only on `streamState.isActive`; updated to `viewModel.isEncodingActive` so starting a local recording also masks any revealed stream key immediately.
- **ViewModel log secret redaction (Fixed)**: `StreamViewModel.appendLog` now redacts all configured stream keys and embedded RTMP URL credentials before appending to the visible/copyable log buffer.
- **Snapshot privacy (Fixed)**: `StudioSnapshotTests` uses a generic `/Users/studio/Movies/StreamShadows` path so committed documentation screenshots contain no host username.
- **Existing controls verified**: `KeychainStore` uses `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`; `RTMPStreamer` strips `FFREPORT`, redacts tee-escaped keys and URL passwords, uses `0o700` temp dirs and `0o600` FIFOs (software path), and closes unused parent pipe file descriptors after spawn.

---

## 4. Packaging & Installation

- **Bundle**: `dist/StreamShadows.app` (`2.2.0`, build `17`, `arm64`)
- **Archive**: `dist/StreamShadows-2.2.0-mac-arm64.zip`
- **SHA-256**: `f7907e6b6a26ff4bb40d4a36791338af0dd8dd6b5c7a917b15ad9e383e60a1d4`
- **Signing Identity**: `Apple Development: Created via API (3RCC44MNJ5)` (`TeamIdentifier=MJ53Q33F9P`)
- **Local Installation**: Installed to `/Applications/StreamShadows.app` and verified running; previous `2.1.0` (build 16) installation backed up before replacement.
