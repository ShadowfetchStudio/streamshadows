# Changelog

## 2.2.0

Build 17 for Apple silicon, macOS 14 or later.

- **52% lower Apple Silicon streaming latency (YouTube Ultra-Low Latency)**: Replaced the FFmpeg `h264_videotoolbox` raw-pipe path with a native Apple Silicon `VideoToolboxEncoder` (`VTCompressionSession`) feeding a zero-probe single-pipe Matroska (`V_MPEG4/ISO/AVC` + 48 kHz PCM) remuxer (`-c:v copy`). Cuts local 720p30 capture-change-to-decoded-pixel latency on Apple M6 from **193.5 ms → 92.7 ms** median (**52.1% reduction**, max 204.2 ms → 101.8 ms) and first-byte RTMP arrival from **255 ms → 104 ms** (**59% faster**), while maintaining true hardware CBR (~2,740–2,850 kbps on low-motion 3,000 kbps scenes) with zero dropped frames.
- **Zero-backlog latest-frame delivery & phase-locked compositor**: Replaced `RTMPStreamer`'s 6-frame FIFO video queue with a 1-slot drop-oldest mailbox, added phase-locked immediate frame dispatch in `FrameCompositor`, reduced `ScreenCaptureKit` `queueDepth` from 5 to 3, tightened audio queue bounds (`8` chunks) with +21 ms AAC priming alignment and `-max_interleave_delta 1000`, and enabled `-tcp_nodelay 1` on single- and multi-destination RTMP(S) sockets.
- **Stream Latency Mode (`Ultra-Low` / `Balanced`) & live encode telemetry**: Added a **Stream latency** selector in **Output** (defaults to **Ultra-Low**: 1-second keyframes, Baseline zero-DPB reordering, and `TCP_NODELAY` paired with YouTube Studio's Ultra-low latency setting), a live `Ultra-Low` badge and measured encode latency readout (`ms enc`) in the broadcast header, and inline YouTube Ultra-Low readiness guidance in **Destinations**.
- **Focus Preview (`⌘⇧F`) & security hardening**: Added a one-click **Focus Preview** toggle in the monitor header (and `Broadcast → Focus Preview` menu shortcut) to collapse the right inspector sidebar during gameplay, auto-masked revealed stream keys when local recording starts (not only when streaming starts), and added secret redaction to `StreamViewModel` log lines.

## 2.0.0

Build 14 for Apple silicon, macOS 14 or later.

- **Custom RTMP(S) destination**: Stream to Kick, Rumble, Facebook Live, Restream, or any custom `rtmp://` / `rtmps://` server alongside YouTube, Twitch, and X, with full Keychain storage and secret redaction.
- **Scene presets with hotkeys (`⌘1`–`⌘3`)**: Built-in **Gameplay**, **Game + Cam**, and **Just Chatting** scenes in a dedicated strip under the preview monitor. Save your current source, PiP layout, and mute states back into any scene with one click or right-click.
- **Auto Audio Ducking & Headphone Mic Monitor**: Smoothly lower Desktop Sound while speaking (0%–70% configurable in Mic FX, with a live `DUCK` badge on the Desktop strip), and toggle low-latency local headphone mic monitoring with `excludesCurrentProcessAudio` enabled in ScreenCaptureKit to prevent audio echo loops.
- **Live Stream Health & Bitrate Sparkline**: Color-coded stream health indicator (`Healthy` / `Fair` / `Degraded`) and a live 32-sample bitrate sparkline with target reference line in the broadcast header.
- **SIMD NV12 live pipe & 1440p30/1440p60 presets**: Added an Apple `Accelerate` (`vImage`) BGRA → NV12 BT.709 converter in `RTMPStreamer` that cuts live pipe bandwidth by 62.5% and feeds NV12 directly to VideoToolbox, plus new **1440p30 (8,000 kbps)** and **1440p60 (12,000 kbps)** presets.

## 1.6.1

Build 13 for Apple silicon, macOS 14 or later.

- **Fixed gameplay bitrate drops (VideoToolbox & x264)**: Enabled true constant bitrate (`-constant_bit_rate true`, `-profile:v high`, `-coder cabac`, `-prio_speed true`, native `-pix_fmt nv12`) for Apple VideoToolbox and removed the conflicting `-maxrate` flag that silently disabled CBR and caused bitrate to collapse during gameplay and low-motion scenes. Enabled `nal-hrd=cbr:force-cfr=1` with `-minrate` for software x264.
- **Eliminated GPU contention during gameplay**: Added a zero-GPU direct BGRA copy fast path in `FrameCompositor` for 1:1 full-screen capture so encoding never stalls behind a saturated 3D game GPU, and raised `FrameBufferPool` capacity to 10 frames.
- **Stronger capture & multistream buffering**: Increased ScreenCaptureKit `queueDepth` (3 → 5), FFmpeg input `-thread_queue_size` (video 4 → 16, audio 12 → 32), Swift pending write limits (video 2 → 6, audio 12 → 24), and multistream FIFO `queue_size` (60 → 240 packets, ~3 seconds) to absorb gameplay and network jitter without keyframe-drop bitrate cascades.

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
