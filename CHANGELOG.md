# Changelog

## Unreleased

A take that replaces an approved recording keeps that file's permissions, ACLs, creation date, Finder tags and other extended attributes again. The software publisher sends capture NV12 straight to x264 with four slice threads, which cut encoder cycles by 9.4% at 720p30 and 14.4% at 1080p60. [Round 12 results and open checks](.ai-learning/CRUCIBLE_2026-12-17_R12.md).

If a recording volume cannot atomically exchange files, StreamShadows now saves a separate numbered take and returns its actual location. [Round 11 results and open checks](.ai-learning/CRUCIBLE_2026-12-17_R11.md).

The recorder swaps a new take into place in one step and returns any file another app saved there after the check. [Round 10 results and open checks](.ai-learning/CRUCIBLE_2026-12-17_R10.md).

The recorder checks for another editor’s changes before replacing an existing take, even when the file size and modification time still match. [Round 9 results and open checks](.ai-learning/CRUCIBLE_2026-12-17_R9.md).

Recording finalization now rejects empty files and nonregular paths before replacing a previous take. [Round 8 results and open checks](.ai-learning/CRUCIBLE_2026-12-17_R8.md).

Build 41 separates startup, encoder and send drops in Performance. The five-minute test covered 12 outputs with 9 frames replaced before encoding. [Round 7 results and open checks](.ai-learning/CRUCIBLE_2026-12-17_R7.md).

All 24 local outputs passed timestamp checks. The software publisher replaced 99 pending frames during the half-hour exercise. [Round 6 results and open checks](.ai-learning/CRUCIBLE_2026-12-17_R6.md).

A muted slate no longer starts the microphone session. Unmuting still enables narration when the microphone is enabled and authorized. [Round 5 results and open checks](.ai-learning/CRUCIBLE_2026-12-16_R5.md).

Added a [continuous review](.ai-learning/LEARNING_LOOP.md) with measured baselines, five prioritized experiments and automated checks for missing evidence and stale updates.

The menu bar now names StreamShadows and includes the broadcast state when present. Incomplete staged apps are rejected before replacement. [Verification](.ai-learning/CRUCIBLE_2026-12-16_R4.md).

### StreamShadows for Mac · 3.6.1 build 39

Local MP4 and MOV recordings request one-second keyframes. The staging test now requires a decoded frame before stop as well as the 32 KiB and 4.8 s checks. Build scripts now stage the complete Mac app before replacing the previous output in one filesystem operation. A mismatched bundle identifier stops replacement. Workflow tests now use isolated credential stores for stream keys, server addresses and browser sources. See the [Crucible review](.ai-learning/CRUCIBLE_2026-12-16_R4.md).

## 3.6.1

Build 36 for Apple silicon and macOS 14 or later.

- **MP4 and MOV recordings flush sooner.** Local fragmented MP4/MOV recordings now pass `-flush_packets 1` to FFmpeg, shrinking the first-fragment buffer window on disk from ~6.5 s to ~4.1 s to reduce data loss on sudden crash or disk-full.
- **Clearer mid-stream disconnect messages.** A connection that drops after going live now reports “Lost connection to the ingest server” instead of “Could not connect to the ingest server”, avoiding unnecessary URL or port troubleshooting.
- **Cleaner route and teardown lifecycle.** Multistream route writers and replay clip exports close unused pipe ends immediately after launching FFmpeg, use weak captures on teardown/retry timers, and skip retaining pooled frames when a consumer is already nil during teardown.
- **Accessibility refinements.** Added VoiceOver labels for the Library type filter, loading indicator, Studio messages popover, and Update progress indicator, and hid the decorative Quick Actions search icon from assistive tech.
- **Test hygiene.** Raised the local loopback receiver wait from 3 s to 10 s to remove host-load flakes, and switched test defaults to in-memory storage so test runs no longer leave empty `.plist` files in `~/Library/Preferences`.

[Crucible Round 2 report: fixes, tests, soak results and limitations](.ai-learning/CRUCIBLE_2026-12-16_R2.md)

## 3.6.0

Build 35 for Apple silicon and macOS 14 or later.

- **Reconnect through longer outages.** A dropped stream keeps retrying (2, 4, 8, then every 15 seconds) for 5 minutes by default instead of giving up after five attempts. Choose 1, 5 or 15 minutes or Until I stop under Settings → Broadcast. The transport bar, window subtitle and menu bar show the attempt and the time left, and Cancel Retry stops at any time. Local recording continues throughout.
- **Destinations retry on their own.** After three quick retries, a dropped multistream destination tries again every 15 seconds for the same time while the other destinations keep streaming. Its card shows when it will stop trying.
- **Know when something goes wrong in the background.** The menu bar shows RECONNECTING, OFFLINE, LIVE · RETRYING, LIVE · DEST LOST and REC STOPPED. Notifications cover a dropped, reconnected or ended stream, a dropped or disconnected destination and a recording that stopped on its own. Permission is requested the first time you go live or record. VoiceOver announces going live, reconnecting, reconnecting successfully, a stream ending by failure and a recording stopping. An optional alert sound is off by default.
- **Long broadcasts no longer use more and more memory.** Each connection to a streaming service kept a copy of everything it had sent, so the app’s memory use grew with the stream for as long as the connection lasted: about 1 GB an hour in a 3 Mb/s test with two destinations. In the same test it now grows about 8 MB in an hour.
- **A silent destination is noticed sooner.** When one multistream destination's connection hung without closing, it kept showing Sending for about 30 seconds, and a shorter hang was never noticed at all. It now retries within about 20 seconds of its last frame, as a single destination already did, while the other destinations keep streaming.
- **Software encoding starts reliably.** With the software (x264) encoder, a slow first frame could make FFmpeg stop the stream at once with “Error muxing a packet”. Streams now open with a tenth of a second of silence so the first audio and video always reach FFmpeg in order.
- **Stopping right after Record is not an error.** Pressing Stop before the first frame used to leave an unplayable take listed as Interrupted, show a recording error and post a notification. The studio now returns to idle and notes that nothing was recorded. Takes with any picture, or with more than two seconds of sound, are still kept for recovery.
- **Profiles keep the reconnect window.** Saving a Studio profile now includes how long Reconnect keeps trying, and applying it restores that choice. Older profiles leave the current window unchanged.

Outages were simulated on this Mac with a local fault proxy. Real provider outages, Wi-Fi loss, real sleep, Notification Center banners and VoiceOver by ear were not checked.

[Crucible report: tests, soak results and limitations](.ai-learning/CRUCIBLE_2026-12-16.md)

## 3.5.0

Build 34 for Apple silicon and macOS 14 or later.

- **Find shortcuts by task.** Open Settings → Shortcuts, press ⌘F and type a word such as “replay”. Quick Actions (⌘K) now takes you directly to Broadcast settings for reconnect, preflight and stop confirmation.
- **Work faster in the Library.** Combine a title and format such as `game mov`. Select a finished take and press Return to rename or Space to preview. Interrupted takes stay separate from previewable files.
- **Read audio peaks more accurately.** The meter holds the loudest sample until the next display update and clears stale levels on mute or source changes.
- **Reduce idle activity.** Static offline previews update when something changes. The mixer sleeps when offline with no active input or monitoring.
- **Compatibility change.** Server URLs containing a username or password are blocked before publishing to keep credentials out of FFmpeg arguments. Saved addresses remain available for editing. Use a login-free server URL and a separate stream key. Login-only servers are unsupported.
- **Recover from interruptions.** An incomplete destination edit prompts you to re-enter the affected field. Quitting with a stuck replay export or recovery now has a time limit. Check the Library for recoverable material after a forced stop.

[Engineering review and measurements](.ai-learning/REVIEW-3.5.0.md)

## 3.4.0

Build 33 for Apple silicon and macOS 14 or later.

- Set Up Stream and the Broadcast menu take you to the missing prerequisite. A missing key or server opens its service directly. No setup action enables a service or starts a broadcast on its own.
- Preflight lists all incomplete destinations together. Choose a service to edit its connection or use the primary action for the first blocker.
- Turning on an incomplete destination opens its secure editor. A configured destination stays compact.
- Encoder checks now belong to the tested FFmpeg path, encoder and preset. Changing any of those settings hides the old result.

[Product review and verification](.ai-learning/PRODUCT_EXCELLENCE.md)

## 3.3.0

Build 32 for Apple silicon and macOS 14 or later.

- Monitor signal and control recording in a single row on wider windows. A second row keeps readings visible during busy sessions.
- Follow quieter audio meters with distinct peak warnings. Scene and source selections use checkmarks. Quick Actions shows which row Return will run.
- See when every destination stops sending, including in the title bar. A stop confirmation expires if the session changes.
- Keep credentials covered when focus changes. Get more specific setup guidance and read diagnostics without losing your place.
- Protect interrupted takes from conflicting Trash and recovery actions. Delete in Library applies only when the list has focus.

[Review and test results](docs/RELEASE-3.3.0-AUDIT.md)

## 3.2.0

Build 31 for Apple silicon and macOS 14 or later.

- A proper Settings window (⌘,) with General, Broadcast, Shortcuts and Updates. Appearance moved there from the inspector.
- The window now has a standard toolbar for Studio tools, Library, Replay and Schedule, Quick Actions and the inspector. The transport bar says LIVE and REC in words, keeps Record and Go Live together and uses Liquid Glass on macOS 26.
- Ending a broadcast that has been live for 10 seconds or more asks first, from the window, the menus and the menu bar. Global shortcuts still stop at once. You can turn this off in Settings → Broadcast.
- When your Mac sleeps, a recording pauses instead of recording a frozen gap. After wake, a reconnecting stream gets all its attempts again and capture restarts if it stopped.
- Quitting no longer waits forever when a recording drive stalls. After 15 seconds you can quit without waiting; the unfinished take stays recoverable in Library. Quitting also cancels a recovery in progress.
- Starting a stream no longer freezes the window while FFmpeg launches. Canceling a start that is still launching stops it cleanly.
- Library can move recordings and interrupted takes to the Trash, after asking. Recoveries can be canceled. Originals are never changed.
- A browser layer whose page crashes reloads once by itself.
- Leftover update folders from an interrupted update are removed at launch, and update downloads use less CPU.
- File, View and Help menus gained Library, recordings folder, inspector, mixer, focus, guides and help items. Fixed-size fonts were replaced with system text styles.
- New `scripts/install.sh` builds, signs and installs the app in place.

## 3.1.1

Build 30 for Apple silicon and macOS 14 or later.

- Every custom server address is now stored in Keychain and hidden in logs. An address with a stream key pasted into it, such as `rtmp://host/app/<key>`, was previously saved in plain preferences. Existing addresses move on first launch. Versions 3.1.0 and earlier will not see a moved address and will need it entered again.
- If saving a replay fails, StreamShadows now deletes the incomplete file. Previously the Library listed it as an interrupted recording that could not be recovered, and the next launch reported it.

## 3.1.0

Build 29 for Apple silicon and macOS 14 or later.

- Search scenes, tools, settings and streaming services with ⌘K. The redesigned studio gives the preview more room, keeps stop controls visible at compact sizes and remembers the inspector and mixer layout.
- Try a muted slate without sharing a device. Review preflight issues from the status strip and optionally require a review before every manual stream start. Connection details hide automatically.
- Compose with title-safe, thirds and vertical guides. Save a clean PNG from the preview, drag the camera to a corner and right-click to change its shape or size.
- Drag text and images, duplicate layers, undo and redo edits, and choose from four title treatments and four slate backgrounds. Reorder scenes and update profiles without losing saved shortcuts.
- Save shorter highlights from a running replay buffer, set an automatic stop for a recording, and search, filter and sort recordings and recoverable files.
- Switch between portrait and landscape presets, see peak levels in dB and use the compact mixer while recording or streaming.
- Keep distinct video timestamps when two hardware-encoded frames arrive in the same millisecond. Reconnected destinations and saved replays now skip audio that predates their first video frame.
- Start the stream clock on the first delivered video frame and allow enough time for AAC to start after an encoder delay. A busy destination can resume audio while it waits for the next video keyframe.

[Release verification](docs/RELEASE-3.1.0-AUDIT.md)

## 3.0.0

Build 28 for Apple silicon and macOS 14 or later.

- Create title slates, edit scene layouts, add text, images or HTTPS browser layers, switch output profiles and choose a vertical canvas.
- Save the last 30–120 seconds as MP4, schedule recordings and recover interrupted files from the recording library. Finalization runs asynchronously. Low storage stops only the recorder.
- Monitor the outgoing mix through headphones and add isolated stereo desktop and microphone tracks to MP4, MOV and MKV. Microphone, desktop and master mute settings now survive a restart.
- Share one video encode across independently restartable destinations. StreamShadows supplies stream keys directly to ingest servers and keeps them out of FFmpeg’s command line.
- Check readiness locally, inspect render and encoder timing, reduce preview load and control the studio with optional global shortcuts.
- Opt in to signed updates at quit. Run screenshot comparisons, recovery and synthetic media checks locally or in the macOS workflow. The signed app also supports `--check-encoder` for a local test without opening the studio.

[Release verification](docs/RELEASE-3.0.0-AUDIT.md)

## 2.8.0

Build 27 for Apple silicon, macOS 14 or later.

- **Apple Pro Studio Visual Redesign:** Replaced the teal-slate palette with color-neutral charcoal Dark Mode (`#161618` / `#222225`) and crisp Apple Light Mode (`#F5F5F7` / `#FFFFFF`), Apple System Blue active controls (`#007AFF` / `#0A84FF`), Apple System Green connection health (`#248A3D` / `#30D158`), and Apple System Red live/stop indicators (`#D70015` / `#FF3B30`).
- **In-App Appearance Control:** Added a persisted `System` / `Light` / `Dark` appearance switcher under **Output → Appearance** with instant live switching across the studio window.
- **Broadcast-Standard Audio Meters:** Upgraded `LevelMeterView` to Apple Logic/Final Cut green → amber → red peak segments with crisp rounded geometry.
- **Refreshed Studio Documentation:** Regenerated all 6 Studio Light, Dark, Output, Uplink-Limited, Compact, and Setup screenshots via `StudioSnapshotTests`.

[2.8.0 audit and verification](docs/RELEASE-2.8.0-AUDIT.md)

## 2.7.1

Build 26 for Apple silicon, macOS 14 or later.

- Reduce repeated bitrate swings on fluctuating Wi-Fi. Single-destination hardware streams remember recent congestion and try a smaller increase before returning to normal recovery.
- Apply the same pacing protection to emergency bitrate cuts when queued video expires.
- Choose **Copy report** in **Live connection** or **Last stream** to copy numeric performance readings, queue spikes and observed bitrate changes. The report excludes destination addresses, keys and logs.

[Wi-Fi recovery measurements and verification](docs/RELEASE-2.7.1-AUDIT.md)

## 2.7.0

Build 25 for Apple silicon, macOS 14 or later.

- Pace single-destination VideoToolbox streams after upload stalls. Keep H.264 decode and presentation times on the same capture clock at 30 and 60 fps.
- Distinguish repeated queue pressure from brief jitter. Reduce bitrate in smaller steps under moderate pressure and ease it back up after the path clears.
- Open **Connection** to see local send pace, TCP queue delay, queue jitter, a 60-second chart and session peaks. Review the most recent stream in **Output** after stopping.

## 2.6.1

Build 24 for Apple silicon, macOS 14 or later.

- Local recordings use the mixer's capture timestamps for audio. When a delayed callback delivers several audio blocks together, the recorder keeps their original spacing. In a build-23 reproduction, 20 ms of source silence became 84 ms in the decoded take.

[Recording timing and verification](docs/RELEASE-2.6.1-AUDIT.md)

## 2.6.0

Build 23 for Apple silicon, macOS 14 or later.

- Isolates a congested multistream destination from healthy receivers. The publisher releases drained packet payloads as soon as its queue empties.
- Restores video for late-joining software-encoded destinations when few frames arrive. The next available frame at the keyframe deadline can restart decoding. After capture pauses, software audio and video advance on the same clock so video resumes promptly.
- Gives camera-only sessions the same early compositor wake-up as display capture. After an audio processing stall, the mixer skips expired input while preserving fresh samples and the configured microphone sync delay.
- Gives the studio a dedicated broadcast status strip and clearer access to the preview, scenes, mixer and inspector.
- Persists only the setting being edited during mixer adjustments. Server addresses with credentials or query strings move into Keychain, and RTMPS explicitly requests peer certificate verification. A failed Keychain deletion leaves the destination disabled and available for retry.
- Fixes a recording finalization defect that could discard valid media after the live size meter read an empty staging file. Unreadable takes are kept for recovery.
- Protects competing takes. Automatic names resolve collisions, and the save panel remembers which file the operator approved for replacement before a countdown.

See the [release audit](docs/RELEASE-2.6.0-AUDIT.md) for measurements and verification.

## 2.5.2

Build 22 for Apple silicon, macOS 14 or later.

- **Fixed YouTube's "faster than realtime" warning at its real source.** FFmpeg owns the RTMP socket, so when the uplink slowed (common on Wi-Fi) up to two seconds of stream piled up in the connection's send queue and on the network path, out of StreamShadows' sight: its own queue stayed nearly empty and it kept sending at full bitrate. When the link recovered, that backlog drained at link speed, and the ingest server received about 2.5 seconds of video in one second. StreamShadows now reads the connection's queued bytes (unsent plus unacknowledged) every 50 ms (`SocketBacklog`). Each packet is judged by the time it will really leave, and the bitrate controller sees the whole delay. Stale content is skipped before it reaches the socket, so the backlog stays inside the latency budget.
- Congested-uplink run (45 s, 1080p30, Ultra-Low), before → after:
  - Most video delivered in one second: 2.48 s → 1.49 s.
  - Video sent ahead of real time: 1.98 s → 0.57 s.
  - p95 delay: 1.33 s → 0.47 s.
  - The steady-uplink run is unchanged at 0.99 s of video per second.
- The uplink bench now also reports `mediaAhead` and `mediaPerSec`, measured from the receiver's packet timestamps as they arrive.
- For YouTube, keep Ultra-Low latency. Balanced allows a larger backlog, so its catch-up bursts are bigger (1.78 s in one second in the same run).

## 2.5.1

Build 21 for Apple silicon, macOS 14 or later.

- **Fixed YouTube's "Your encoder is sending data faster than realtime" warning.** When the uplink stalled, StreamShadows correctly skipped content older than the latency budget, but the packets after the skip kept their capture timestamps. The stream timeline then jumped ahead by the skipped span at once, so ingest servers saw seconds of media arrive in an instant. The sender now closes every such gap as it writes (`LiveTimeline`), moving audio and video by the same offset. Media time never runs ahead of real time, and A/V sync is unchanged.
- **Sharper hardware-encoded stream.** Ultra-Low latency no longer drops to the H.264 Baseline profile. Frame reordering was already off, so High profile with CABAC adds no decode delay and gives a noticeably cleaner picture at the same bitrate. The encoder also no longer asks VideoToolbox to trade quality for speed: the Apple silicon media engine encodes 1080p60 well inside real time without it.
- **1080p30 streams at 6,000 kbps** (was 4,500), matching 1080p60 and within Twitch's limit. Detailed games such as World of Warcraft no longer smear at 1080p. Service caps in each destination's publishing profile still apply.
- Congested-uplink run (60 s, 1080p30, Ultra-Low): median delay 168 ms, last 10 s 168 ms, 0 drops. The delay stays bounded as before.

## 2.5.0

Build 20 for Apple silicon, macOS 14 or later.

- **17 native streaming destinations**: Added native support for **Kick**, **Facebook Live**, **Instagram Live**, **TikTok LIVE**, **LinkedIn Live**, **Rumble**, **Steam Broadcasting**, **Vimeo**, **Restream**, **SOOP**, **CHZZK**, **Bilibili Live**, and **Picarto** alongside **YouTube**, **Twitch**, **X (Twitter)**, and **Custom RTMP(S)** — with verified default RTMPS/RTMP ingest URLs, per-service setup guidance, and one-click dashboard links.
- **Unified `PublishingProfile` & automatic encoder caps**: Every enabled destination shares a single encode governed by the strictest enabled service's documented limits (e.g., X 30 fps ≥1080p / 128 kbps audio / 3 s solo keyframe; LinkedIn 30 fps / 6,000 kbps / 128 kbps; Facebook 9,000 kbps / 128 kbps; Steam 7,000 kbps / 128 kbps; SOOP 8,000 kbps; CHZZK 8,000 kbps / 1 s keyframe; Picarto 3,500 kbps), plus clear inline warnings for resolution caps (1080p max) and portrait-first services (Instagram Live, TikTok LIVE). Local recording continues to use the full Output preset.
- **Redesigned Destinations inspector & broadcast header**: Add or remove services from a categorized **+ Add** menu (Social & Creator, Gaming, Video & Restreaming), see a live summary of the exact resolution, frame rate, bitrate, audio, and keyframe interval every destination will receive, and view high-contrast brand monogram badges and scrollable platform chips in the broadcast header.
- **Faster Keychain startup & safe removal**: Batched Keychain attribute enumeration loads only existing keys on startup (avoiding 17 sequential lookups or repeated prompts on locked Keychains), and removing a destination cleanly turns it off and deletes its Keychain stream key.

## 2.4.0

Build 19 for Apple silicon, macOS 14 or later.

- **Fixed frozen / locked-pause live preview screen.** Previously, `isPreviewWindowHidden` initialized to `true` and relied on `NSWindow.occlusionState` notifications (which frequently report non-visible across macOS Spaces, Stage Manager, sheets/popovers, or initial layout), locking the preview compositor paused on a static screenshot. In addition, `SCStreamConfiguration.queueDepth = 3` could starve ScreenCaptureKit's IOSurface pool under GPU load. Preview now defaults to active, only auto-pauses when the window is genuinely miniaturized/closed or the app is hidden, raises `queueDepth` to `6`, clears stale frames on source retry, and adds an explicit **Pause / Resume Preview** button with a visible `PREVIEW PAUSED` overlay when manually paused.
- **Hardware-composited `CALayer` live preview & studio UI polish.** Replaced SwiftUI `Image(cgImage)` frame diffing with a direct `CALayer.contents` preview surface (`PreviewLayerView`), added an active source badge in the preview header, and added double-click-to-reset (`100%`) on audio mixer volume readouts.
- **Major hot-path performance gains (84.6% faster combined DSP + packet framing).** Vectorized `AudioMixer` (`mixToInt16PCM`, `stepDuckingGain`, `applyNoiseGate`, and peak metering) with Apple `Accelerate` (`vDSP`), added preview-resolution direct compositing when offline, replaced `NSRegularExpression` in `RTMPStreamer.parseProgressLine` with a zero-regex scanner, and eliminated intermediate array allocations in `TimestampedCapture.packetPrefix`. Release benchmark (`PerformanceBenchmarkTests`): `mixToInt16PCM` **4.20 ms → 1.01 ms (−76.0%)**, `dspGateDuck` **4.47 ms → 0.23 ms (−94.9%)**, `mkvPrefix` **12.29 ms → 1.98 ms (−83.9%)**.
- **5.5% leaner codebase & security hardening.** Reduced `Sources/StreamShadows/` from **9,511 → 8,989 LOC (−5.49%)** with zero functionality removed; hardened `KeychainStore` updates with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` and guarded relative recording paths in `LocalRecorder.buildFFmpegArguments`.
- **Platform policy.** Explicitly documented that StreamShadows is maintained for macOS Apple silicon only (Linux and Windows are not supported or updated going forward).

## 2.3.0

Build 18 for Apple silicon, macOS 14 or later.

- **Fixed stream delay that kept rising on a slow or busy uplink.** In 2.2.0 the hardware encoder's output went into an unbounded queue, and macOS let the TCP socket buffer grow to 4 MB, roughly 7 seconds of a 1080p30 stream. Neither ever dropped anything, so on a connection slightly slower than the stream the delay grew for as long as you stayed live. Encoded packets now carry their capture time. Anything older than the latency budget (0.5 s in Ultra-Low, 1.2 s in Balanced) is skipped, and the stream resumes on a fresh keyframe. The socket buffer is limited to a fraction of a second. On a modeled congested uplink at 1080p30 (3 runs each), median delay fell from **2.59 s to 0.22 s (−92%)**, p95 from **4.42 s to 1.39 s (−69%)**, and the last 10 s of a 90 s run from **3.86 s to 0.22 s (−94%)**.
- **Uplink congestion control for the Apple hardware encoder.** When the uplink can't keep up, the video bitrate steps down 30% at a time, to no lower than 40% of the preset. After 10 calm seconds it climbs back 15% at a time. VideoToolbox ignores constant-bitrate changes on a running session, so StreamShadows replaces the session and starts it on a keyframe. Every keyframe now carries SPS/PPS, and the H.264 level is fixed (4.2, or 5.1 above 1080p60), so the stream stays decodable across changes.
- **Fixed the software (x264) stream freezing on a congested uplink.** FFmpeg's `-r` padded skipped frames with duplicates, encoded them at full bitrate, and fell further behind (up to a 48 s delay with a frozen picture). The live output is now variable frame rate (`-fps_mode vfr`), so skipped frames stay skipped. Millisecond filter and encoder timebases keep frames that FFmpeg reads in a burst (common on slower Macs), and x264 is told the real frame rate so constant bitrate holds on static scenes.
- **Audio stays on the video clock.** Live audio timestamps now come from the same clock as the video. Lost or late chunks leave a gap instead of shifting later audio earlier.
- **Honest live telemetry.** The header shows **ms send** (capture to network handoff) instead of the 3 ms encoder time, which looked healthy even while viewers fell seconds behind. It also shows **Uplink limited · N kbps** when congestion control is active, and Stream Health uses both.
- **Repeatable latency measurement.** `scripts/measure-uplink-latency.sh` and `UplinkLatencyTests` measure capture-to-decoded-frame latency through a paced local relay with a bar-code frame marker. Reports for this release are in `docs/benchmarks/2.3.0/`.
- **Tests.** Added `LiveSendQueueTests` (queue, congestion control, audio clock, FFmpeg arguments). Fixed the stress matrix's X frame-rate expectation for 1440p60.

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
