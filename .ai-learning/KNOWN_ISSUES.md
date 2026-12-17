# Known issues (open)

**[Round 13 · Two local destinations](CRUCIBLE_2026-12-17_R13.md)** · The healthy receiver had one 105 ms video interval. On the disrupted route, within-segment gaps reached 4.4 s for video and 3.84 s for audio. A successful reconnect cannot restore those intervals. These software-encoded local results do not establish performance on a provider or Wi-Fi link.

**Round 12 · 3.6.1 build 46** · [Review](CRUCIBLE_2026-12-17_R12.md). Late-join audio loss under contention is scheduling pressure: in 4 starved runs every missing sample matched the publisher's stale-block count, and 13 runs at other fixed budgets lost none. The four-thread encoder has not yet run the 600-second loopback. Test real removable media and hot unplug during the final exchange.

**Round 11 · 3.6.1 build 45** · [Review](CRUCIBLE_2026-12-17_R11.md). Sparse late-join audio continuity under contention remains open. Test real removable media and hot unplug during the final exchange.

**Round 10 · 3.6.1 build 44** · [Review](CRUCIBLE_2026-12-17_R10.md). Volumes that cannot swap files, such as exFAT, still use the earlier replacement. A third save during the swap back can still be lost. The new take no longer inherits the prior take’s permissions or tags. Physical uplink congestion and microphone-enabled teardown remain unverified.

**Round 9 · 3.6.1 build 43** · [Review](CRUCIBLE_2026-12-17_R9.md). A change in metadata can also force a retry. Filesystem timestamp precision varies. A concurrent rename after verification can still race replacement. Physical uplink congestion and microphone-enabled teardown remain unverified.

**Round 8 · 3.6.1 build 42** · [Review](CRUCIBLE_2026-12-17_R8.md). A nonempty file is not proof of valid video. Replacement can still race a concurrent rename after the check. Microphone-enabled preview teardown and physical uplink congestion remain untested.

**Round 7 · 3.6.1 build 41** · [Review](CRUCIBLE_2026-12-17_R7.md). The diagnostics identify pressure. They do not prevent dropped frames. Audio-enabled preview teardown still needs a dedicated test device.

**Round 6 · 3.6.1 build 40** · [Review](CRUCIBLE_2026-12-17_R6.md). Encoder pressure and the earlier audio preview allocation report remain open. Muted slate checks cannot verify microphone teardown or live service behavior.

**Round 5 · 3.6.1 build 40** · [Review](CRUCIBLE_2026-12-16_R5.md). Publisher drops and the earlier audio-enabled preview allocation report remain open.

## 3.5.0 constraints

- Embedded URL logins are now rejected. Retain older addresses for editing. Servers that require this form of authentication need a protected alternative.
- Pending destination flags handle failed writes and interrupted debounces. UserDefaults and Keychain do not form a single power-loss-safe transaction. Test both stores and removal before changing the order of operations.
- Quitting during export can still leave incomplete or unusable bytes, particularly on blocked storage. Check Library and preserve originals. See [3.5 review](REVIEW-3.5.0.md).

Earlier findings follow. Active capture and system sleep still need hardware profiling.

## First batch (reconnect window), open

- Reconnect and destination retry are verified on loopback only, not against a real provider outage, Wi-Fi loss or real sleep.
- Notification banners are skipped outside an app bundle, so tests do not cover posting or the permission prompt.
- ~~Studio profiles save the reconnect toggle but not the reconnect window.~~ Fixed in fca01cd (Crucible 2026-12-16). Test: `testProfilesKeepFramingAndReplaySettingsAndLoadOldProfileFormat`.
- ~~`swift build --build-tests` fails~~ Not a defect: release builds turn off testability and the tests use `@testable import`. Use `swift test`, a debug build, or `-Xswiftc -enable-testing`. Documented in docs/DEVELOPMENT.md.

## Crucible 2026-12-16 · fixed

- ~~Memory footprint grows by the stream bitrate for the life of each RTMP connection.~~ `RTMPCommandFilter` buffered with `Data.removeFirst`, which only advances the slice start, so every relayed byte stayed allocated. RSS stayed near 60 MiB because the old bytes were compressed; the footprint rose about 980 MiB an hour in the 30-minute two-destination soak at 3 Mb/s, falling only when a connection was replaced. The earlier hour-long endurance test reported RSS and started a new session about every minute, which released the buffer, so it missed this. Fixed in 9c6ec88. Test: `testRTMPCommandFilterKeepsMemoryFlatOverALongStream` (307 MiB held before, under 32 MiB after).
- ~~A multistream destination whose connection hangs keeps showing Sending.~~ FFmpeg 7+ prints its stats line on a timer even while the muxer is blocked, and each route counted any stats line as progress, so the 15 s route watchdog never fired. A hang shorter than about 30 s went unnoticed; the real-pipeline test measured 31.9 s before the route left Sending. Routes now count progress only when the frame count advances, like the main publisher. Fixed in 5df3751; 17.8 s after the fix. Tests: `testStalledRouteRestartsWhileFFmpegKeepsPrintingTheSameFrameCount`, opt-in `testStalledDestinationIsDetectedWhileItsPeerKeepsSending`.
- ~~Stopping right after Record leaves an unplayable take listed as Interrupted and reports an error.~~ Fixed in 235a437. Tests: `testStopBeforeAnyPictureDiscardsTheTakeButKeepsOneWithSound`, `testRecordThenImmediateStopReturnsQuietlyToIdle`.

## Crucible 2026-12-16 · open

See [CRUCIBLE_2026-12-16.md](CRUCIBLE_2026-12-16.md).

- **An in-progress MP4 take reaches disk about 6 s after Record, then in 2 s fragments.** Fragmented MP4 is written one keyframe interval at a time, and FFmpeg's muxer held the first two fragments until about 6.5 s into the take in the volume stress test (plain FFmpeg writes the first at 2 s). A crash or a volume filled by another app can lose up to the last several seconds. The app's own space reserve stops and saves takes before this happens. One measurement; low severity.
- **A mid-stream connection reset is reported as "Could not connect to the ingest server…".** The wording fits a failed first connection, not a drop. Cosmetic.
- **Give-up lands just after the window.** The last attempt starts at the deadline and fails on its own timeout: with a 1-minute window the soaks measured 60.8 and 60.9 s for a destination and 60.1 s for a single stream.
- **Small residual memory growth with two destinations.** The 1 h two-destination soak grew the footprint 8 MiB (28.5 → 36.6 MiB, +8.3 MiB/h); the 30 min single-destination run stayed flat and its heap grew 192 KB. Unexplained; a 4 h run will show whether it levels off (O6 in the Crucible report).
- `testTransientMultistreamDisconnectRecovers` failed once in a full run under load (host load average 6.4) with "Local FFmpeg receiver did not start listening for YouTube" (its 3 s receiver wait), then passed 3 of 3 alone. Test fixture timing; not fixed. The same 3 s wait failed `testSoftwareMultistreamRecoversWhenReceiverStartsLate` once in the CI media step during the 3.6.0 release prep ("did not start listening for X (Twitter)", load about 6.6 from other agents); it passed 3 of 3 alone and the full media step passed on a rerun (load 8–21).
- Test runs leave an empty 42-byte `StreamShadows<Suite>-<UUID>.plist` in `~/Library/Preferences` for every `UserDefaults(suiteName:)` domain a test removes (cfprefsd ignores HOME). 2,053 on this Mac by 2026-12-16, all empty; moved to the Trash that day with the owner's OK. They hold no data. Clean up with `find ~/Library/Preferences -maxdepth 1 -name 'StreamShadows*-????????-????-????-????-????????????.plist' -delete` while no StreamShadows test runs.
- Opt-in test cleanup: launching a QA copy for measurements leaves its preferences domain (`com.shadowfetch.streamshadows.<suffix>`) in ~/Library/Preferences, because cfprefsd ignores HOME. Remove with `defaults delete`.

## Fixed in 3.2.0 (validated, with regression tests)
- ~~Quitting could wait without a bound for the recorder.~~ Validated in code: `shutdown()` awaited `recorder.finish()` with no timeout. Now `waitForRecordingToFinish()` polls `LocalRecorder.finish(timeout:)`, stops after `finalizationLimit` (120 s) or the user's Quit Without Waiting (offered after 15 s), then `forceStop()`. Recovery is canceled at quit through `CommandCancellation`. Tests: `testRecorderFinishReturnsWhenTheMuxerStalls`, `testQuitWaitHonorsQuitWithoutWaitingAndTheLimit`, `testRecoveryCanBeCanceledAndLeavesTheOriginalUnchanged`.
- ~~Starting a single-destination stream blocked the main thread up to 2 s.~~ `launchStreamerProcess` runs `streamer.start` in a detached task; cancel-during-launch is handled by a generation check. Test: `testStreamStartDoesNotBlockAndCancelDuringLaunchEndsIdle`.
- ~~Update staging folders could be orphaned.~~ `StagedUpdate.removeOrphans` at launch (installed bundle only; prefix + UUID name; only `update.zip`/`StreamShadows.app` inside; symlinks kept). Backups `.StreamShadows-<version>-<UUID>.app` are still kept by design. Test: `testOrphanedUpdateFoldersAreRemovedAndEverythingElseIsKept`.
- ~~A browser layer whose web content process dies stayed frozen.~~ Reloads once per 60 s, then reports. Test: `testBrowserLayerReloadsOnceAfterItsContentProcessDies`.

## Open
1. **Inspector is a custom split view**, not `.inspector(isPresented:)`; toolbar items are not in snapshot renders. Low impact.
2. **`RTMPStreamer.onDestinationFailure` is only used by tests** (route failures reach the UI through `onRouteChange`). Kept as a test hook; not a functional bug.
3. **`stopStream()` during a launch defers the stop to the launch task.** Correct by design (no main-actor wait), but any change to `RTMPStreamer.start` locking must keep `testStreamStartDoesNotBlockAndCancelDuringLaunchEndsIdle` green.
4. **CPU with only the preview running is ~2–16 % (median ~7 %)** on a loaded host, display capture included. See PERFORMANCE_BASELINE.md. Worth profiling.
5. **Sleep during a live stream** relies on the existing reconnect path. Verified only by unit test of the wake handler, not on real hardware sleep.

## Release blockers observed (not code)
- Downloads are signed with an Apple Development certificate and are not notarized; Gatekeeper blocks first launch (README explains Open Anyway). Developer ID, hardened runtime and notarization are needed for a normal public release.
- `--bundle-ffmpeg` redistributes FFmpeg; its license terms need review before any bundled release.

## ~~Intermittent local publishing failure · 3.5~~ Root cause found and fixed (8c1ce2b)

Two integration runs hit an FFmpeg mux error on different configurations, and three GitHub CI media runs on main (49495889197, 49498767257, 49513427652) failed the same way in software multistream tests. Cause: on the software (x264) path the first audio packet carries the 22 ms AAC priming offset, and FFmpeg interleaves with `-max_interleave_delta 50000`. When the first x264 picture is slow (load, high presets, lookahead), audio reaches the FLV muxer first, and FLV rejects the picture at 0 ms as out of DTS order ("Error muxing a packet"). Frames that arrive while FFmpeg reads the Matroska header replace each other in the mailbox, so a late first picture is a second way to fail. Software streams now start with 100 ms of silent audio and shift both streams by the same amount. Reproduced red 3 of 3 and green 3 of 3 with `testSoftwareEncoderStartsWhenItsFirstPictureIsLate`. The CI failures and the reproduction match. Of the two 3.5 local failures, the single 1080p60 software output matches the signature (software encoder, mux error, missing audio end); the four-output 1440p60 failure was not re-examined. See [failure history](REVIEW-3.5.0.md).
