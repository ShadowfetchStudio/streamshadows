# StreamShadows 1.6.0 engineering and verification record

## Release summary

December 2, 2026. StreamShadows 1.6.0 (build 12) targets Apple silicon Macs running macOS 14.0 or later.

- **Installed app:** `/Applications/StreamShadows.app` (version `1.6.0`, build `12`, Apple Development `MJ53Q33F9P`, hardened runtime).
- **Executable SHA-256:** `cec54cabc7953e9ba7f8ebfac9daf88581b85bc30882ec5f6fe40d509ba1ebfb` (verified byte-for-byte identical to `dist/StreamShadows.app`).
- **Archive:** `dist/StreamShadows-1.6.0-mac-arm64.zip`
- **Archive SHA-256:** `5ac7d1a430be4540a5b86ec5cd88684210581d464734a6ac62e73c833157dd4f`
- **Rollback backup:** Verified copy of 1.5.0 (build 11, executable SHA-256 `f79e41fda95dbce7b9f63d138fa336ebb1f4659bf2a16a4dcb937a6962831d92`) and validated `com.shadowfetch.streamshadows` preferences plist stored privately outside the repository.

## Improvements verified

### Functionality, security, and reliability
- **Input validation & secret redaction:** Rejected internal whitespace and control characters in ingest URLs and stream keys; extracted embedded URL credentials (`user:password`) for log redaction alongside stream keys.
- **Keychain hardening:** Set `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` on newly added stream keys while preserving full backward compatibility with existing Keychain entries.
- **Subprocess hygiene:** Stripped `FFREPORT` from `LocalRecorder` subprocess environments (matching `RTMPStreamer`) and explicitly closed unused parent pipe descriptors after spawning FFmpeg.
- **Recording & session safety:** Normalized missing file extensions in `LocalRecorder`, guarded telemetry and destination failure callbacks against stale sessions, validated file existence in Reveal Last Recording with a clear user notice when a file was moved or deleted, and added `deinit` observer cleanup in `CaptureManager`.

### Performance
- **AudioMixer:** Replaced per-tick `[Float]` allocations with `mixQueue`-owned scratch buffers and contiguous slice copies in `FloatRingBuffer`, and skipped `applyMicProcessing` when microphone gain is zero.
- **FrameCompositor:** Cached rounded/circle PiP `CIImage` masks and borders instead of regenerating `CIFilter`s every frame, reused the Quartz fallback `CGContext` across frames, and raised `FrameBufferPool` `maxPoolSize` from 4 to 6 for simultaneous 1080p60 streaming and recording.
- **RTMPStreamer, LocalRecorder & ViewModel:** Precompiled the FFmpeg stats `NSRegularExpression`, reused the recording filename `DateFormatter`, and cached running application icons for the window picker.

### Studio UI & accessibility
- Added live `ON AIR`, `REC`, and `PAUSED` badges and the active encoder label (`VideoToolbox` / `x264`) to the preview monitor header.
- Added camera picker and Mirror controls in the preview toolbar for Camera Only mode and a PiP corner switcher for Screen + Cam mode.
- Refined audio mixer strip surfaces and LED meter contrast, added microphone permission/device hints, tinted the active Mic FX button, and added a one-click Reset button in the Mic FX popover.
- Added native Browse and Clear controls for custom FFmpeg paths, live recording bitrate and storage estimates, conditional server Reset buttons with inline RTMP/RTMPS validation hints, and auto-scrolling stream logs.
- Regenerated and visually verified dark (1220 × 780) and compact light (900 × 640) studio snapshots (`docs/images/studio-dark.png`, `docs/images/studio-light.png`).

## Verification & measurements

Tests ran on an Apple M6 Mac mini (12 cores, 24 GB RAM, macOS 27.2.1, Swift 6.4 / Xcode 27.1, FFmpeg/FFprobe 9.0.2):

| Suite / Workload | Result | Key measurements |
| --- | --- | --- |
| `swift test -c release` | Passed (74 executed: 66 passed, 8 opt-in skipped, 0 failures) | Zero compiler warnings; includes hardware VideoToolbox and software x264 loopback & recording tests |
| `testEnduranceMovingRecording` | Passed | `elapsed_s=7.99`, `bytes=2,741,371` (byte-identical), `drops=0`, `decoded_frames=32`, `distinct=23`, `audio_rms=8480` |
| `testMutedOfflineMixerCost` | Passed | `elapsed_s=8.01`, `cpu_ms=13.97` |
| `testSoftwareDecodedLoopbackLatency` | Passed | Trial 1: `59.4 ms` median / `68.4 ms` max; Trial 2: `91.4 ms` median / `100.1 ms` max (improved vs 1.5.0's `92.3 / 105.9 ms`) |
| `testSoftwarePresetMatrix` | Passed (16 decoded files across 720p30, 720p60, 1080p30, 1080p60 × 3 live destinations + HQ recording) | `0` drops at 720p30, 1080p30, and 1080p60; `3` drops at 720p60; first media `217–322 ms` |
| `testEnduranceMixedMedia` (120 s, 3 cycles) | Passed (9 decoded files across MP4, MKV, MOV + 2 RTMP receivers) | `0` dropped frames across all 3 cycles; first media `218–232 ms`; RSS `117.4–121.8 MiB`; child peak `146.1 MiB`; family CPU `84.7–88.6%` |
| Live installed app check | Passed | `/Applications/StreamShadows.app` v1.6.0 build 12 launched cleanly (PID verified, `1.0%` idle CPU, existing preferences preserved) |

## Coverage boundaries

- Public RTMP/RTMPS broadcast delivery to live YouTube, Twitch, and X accounts, fresh-install macOS permission prompts, physical USB device hot-plug, and Gatekeeper notarization assessment on a separate clean Mac remain external checks.
- The downloadable build uses an Apple Development signature (`MJ53Q33F9P`) without a Developer ID notarization ticket.
