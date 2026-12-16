# Known issues (open)

## 3.5.0 constraints

- Embedded URL logins are now rejected. Retain older addresses for editing. Servers that require this form of authentication need a protected alternative.
- Pending destination flags handle failed writes and interrupted debounces. UserDefaults and Keychain do not form a single power-loss-safe transaction. Test both stores and removal before changing the order of operations.
- Quitting during export can still leave incomplete or unusable bytes, particularly on blocked storage. Check Library and preserve originals. See [3.5 review](REVIEW-3.5.0.md).

Earlier findings follow. Active capture and system sleep still need hardware profiling.

## First batch (reconnect window), open

- Reconnect and destination retry are verified on loopback only, not against a real provider outage, Wi-Fi loss or real sleep.
- Notification banners are skipped outside an app bundle, so tests do not cover posting or the permission prompt.
- Studio profiles save the reconnect toggle but not the reconnect window.
- `swift build --build-tests` fails with "unable to resolve Swift module dependency" for the executable target; `swift test` builds and runs. Not compared with the base commit.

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

## Intermittent local publishing failure · 3.5

Two integration runs hit an FFmpeg mux error on different configurations. The next independent matrix and full run passed. Root cause unconfirmed. Preserve encoder and receiver evidence on recurrence and compare with 3.4 under matched load. See [failure history](REVIEW-3.5.0.md).
