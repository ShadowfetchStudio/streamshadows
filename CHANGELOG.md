# Changelog

## 1.6.0

Build 12 for Apple silicon, macOS 14 or later.

- **Studio UI & ergonomics**: Added live `ON AIR` / `REC` / `PAUSED` badges and active encoder readout to the preview monitor header, added camera picker and Mirror / PiP corner controls directly in the preview toolbar, refined mixer surface elevation and LED meters, added microphone permission/device hints and a one-click Reset FX control in the Mic FX popover, added native Browse and Clear controls for custom FFmpeg paths, live recording bitrate and storage estimates, conditional server Reset buttons with inline RTMP/RTMPS validation hints, and auto-scrolling stream logs.
- **Performance & allocation reductions**: Reused `mixQueue` scratch buffers with contiguous ring-buffer copies and skipped muted mic processing in `AudioMixer`, cached rounded/circle PiP `CIImage` masks and reused the Quartz fallback `CGContext` in `FrameCompositor` (with a 6-frame `FrameBufferPool`), precompiled the FFmpeg telemetry regex in `RTMPStreamer`, cached window app icons in `StreamViewModel`, and reused the recording filename `DateFormatter`.
- **Security & reliability**: Hardened `KeychainStore` with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, rejected internal whitespace/control characters in ingest URLs and stream keys, redacted embedded URL credentials from encoder logs, stripped `FFREPORT` from local recorder subprocesses, closed unused parent pipe descriptors after spawning FFmpeg, normalized missing recording file extensions, guarded telemetry/destination failure callbacks against stale sessions, and handled missing files gracefully in Reveal Last Recording.

## 1.5.0

Build 11 for Apple silicon, macOS 14 or later.

- The studio groups recording and live controls around the preview, shows the active capture format, and gives mixer levels, destination status and inspector controls descriptive accessibility labels.
- Reselect a stalled source to restart capture. Window recovery retains the intended game after a temporary discovery gap, and late device callbacks are tied to the original session.
- A Quartz rendering path preserves preview and recording composition when Metal is unavailable. Audio resampling now carries sample timing across microphone and system-audio buffers of different lengths.
- Multi-destination broadcasts with auto-reconnect enabled retry a temporarily unavailable destination while healthy feeds continue. Encoder diagnostics preserve specific failure reasons and redact stream keys.
- Twitch uses encrypted RTMPS for new setups and when resetting the server preset. Upgrades retain explicit server addresses.
- Release packaging checks the bundle version, architecture and signature, verifies the extracted ZIP and writes a SHA-256 checksum. A macOS CI workflow exercises software encoding, recording and package verification.

## 1.4.0

- Improved display and window discovery, added searchable window cards and preview controls, and introduced keyboard shortcuts for switching and refreshing capture targets.
