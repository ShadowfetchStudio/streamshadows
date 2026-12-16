# Architecture

## 3.5.0 changes

- FrameCompositor coalesces offline preview changes. Keep continuous encoder timing independent of the preview, including when the window is hidden. AudioMixer parks its clock only when idle, without active inputs or monitoring. Retain peak amplitude through the next meter publication.
- One monotonic deadline covers recorder finalization, replay export and recovery. On expiry or skip, stop owned workers and allow one second for cleanup. Capture and update shutdown remain separate.
- LibraryIndex holds one sorted snapshot per scan and sort order. Filter with immutable metadata. Never treat a partial file as previewable or a scan failure as an empty folder.
- DestinationChanges marks modified fields before debounce. Restore incomplete fields empty and require re-entry. A reset after interruption must also clear a possible unmarked Keychain item.

## Original map (3.1.0)

Paths are relative to `Sources/StreamShadows/`. `docs/DEVELOPMENT.md` has the maintained source map.

## Media flow

1. **Capture** (`Services/CaptureManager.swift`): ScreenCaptureKit for displays/windows and system audio; AVCaptureSession for camera and microphone. Each source has its own serial queue. Sessions start and stop off the main thread.
2. **Compose** (`Services/FrameCompositor.swift`): CoreImage (Metal or Quartz) renders BGRA frames into a `FrameBufferPool`. `PooledFrameBuffer` is manually reference counted (`retain()` / `recycle()`); each consumer must recycle exactly once.
3. **Mix** (`Services/AudioMixer.swift`): 48 kHz stereo, 20 ms blocks (960 frames), ring buffers, resampling, gate, ducking, soft clip. Optional headphone monitoring in `MicMonitorEngine.swift`.
4. **Publish** (`Services/RTMPStreamer.swift`): one FFmpeg child per session.
   - Hardware path: `VideoToolboxEncoder` produces AVCC packets; FFmpeg only remuxes (`-c:v copy`). Single destination uses `LiveSendQueue` (age-bounded queue, pacer, adaptive bitrate).
   - Software path: NV12 + PCM in one timestamped Matroska stream on stdin (`TimestampedCapture`).
   - One destination: `PublishingConnection` listens on loopback, checks the peer socket belongs to the FFmpeg PID (`SocketBacklog`), then proxies to the real ingest with Network.framework (TLS for RTMPS). `RTMPCommandFilter` swaps equal-length placeholder AMF strings for app, tcUrl and stream key, so FFmpeg never sees the key, server path or query.
   - Several destinations: FFmpeg writes local FLV to stdout; `FLVReader`/`FLVParser` split tags; `DestinationHub` fans out to independent copy-only FFmpeg workers (`OutputRoute`/`RouteWriter`), each with its own bounded queue, retry (3 attempts) and keyframe resync.
5. **Record** (`Services/LocalRecorder.swift`): separate FFmpeg child fed timestamped Matroska; writes to a hidden `.streamshadows-<UUID>.<ext>` staging file beside the destination, then moves it into place (`RecordingDestination.finalize`). Failed or interrupted takes stay as staging files that the Library offers to recover.
6. **Replay** (`Services/ReplayBuffer.swift`): a second publisher in replay mode keeps keyframe-aligned FLV groups in memory (≤120 s, ≤200 MiB); `Clip.save` remuxes them to MP4 through the same staging pattern.

## State and persistence

- `ViewModels/StreamViewModel.swift` (`@MainActor`) owns UI state, split into extensions: `PublishingSession` (start/stop, auto-reconnect up to 5 attempts with backoff), `RecordingSession`, `RecordingTools` (replay, recovery, schedule), `DestinationChanges` (debounced Keychain writes), `SceneManagement`, `StudioProfiles`, `QuickActions`.
- Preferences: `UserDefaults` domain `com.shadowfetch.streamshadows`. Stream keys: Keychain service `com.shadowfetch.streamshadows` (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`). Server addresses with user info, query or fragment: Keychain service `com.shadowfetch.streamshadows.ingest`, with the marker `keychain:ingest` in preferences. Browser-layer URLs: Keychain, keyed by layer UUID.
- Updates (`Services/ReleaseUpdater.swift`): opt-in; GitHub latest release, size + SHA-256 + asset digest checks, `codesign` requirement pinned to team and bundle ID, installs at quit with a backup beside the app.

## Concurrency conventions

- Services are `final class ... @unchecked Sendable` guarded by an `NSLock` (`lock`) plus a `lifecycle` lock for start/stop. Child-process ownership is checked with `process === owner` before acting on callbacks.
- Termination handlers release a `DispatchGroup` (`finalization`) so `stopAndWait` / `finish` can wait for files to finalize.
- SIGPIPE is ignored process-wide (set in `RTMPStreamer`/`LocalRecorder` init) so writes to a dead child return EPIPE.

## Added in 3.2.0
- `UI/SettingsView.swift`: `Settings` scene (General, Broadcast, Shortcuts, Updates). `StreamViewModel.openSettingsHandler` is set by `ContentView` from `@Environment(\.openSettings)`; setting `studioTool` to `.workspace/.shortcuts/.updates` routes there when the handler exists.
- `ViewModels/SessionSafety.swift`: `StreamStatus` (transport text), `streamButtonTitle`, stop confirmation (`requestStreamToggle`, threshold 10 s, `confirmBeforeStopping` preference), sleep/wake observers (`NSWorkspace.willSleep/didWake`).
- Quit: `AppDelegate.applicationShouldTerminate` → `shutdown()` → `waitForRecordingToFinish()` (polls `LocalRecorder.finish(timeout:)`, honours `skipFinalizationWait` and `finalizationLimit`). `FinalizingView` offers Quit Without Waiting after 15 s.
- `CommandCancellation` (`Services/RecordingLibrary.swift`) lets `MediaCommand.run` be canceled; used by recovery.
- Stream start: `launchStreamerProcess` runs `RTMPStreamer.start` in a detached task; `broadcast.launchGeneration/launchTask` resolve a cancel during launch.
- Updates: `StagedUpdate.removeOrphans` at launch; `AppRelease.collect` reads downloads in 64 KiB chunks.
