# Known issues (open)

Ranked by user impact. Updated 2026-12-15 for 3.2.0 (commit range bee1ea1..HEAD).

## Fixed in 3.2.0 (validated, with regression tests)
- ~~Quitting could wait without a bound for the recorder.~~ Validated in code: `shutdown()` awaited `recorder.finish()` with no timeout. Now `waitForRecordingToFinish()` polls `LocalRecorder.finish(timeout:)`, stops after `finalizationLimit` (120 s) or the user's Quit Without Waiting (offered after 15 s), then `forceStop()`. Recovery is canceled at quit through `CommandCancellation`. Tests: `testRecorderFinishReturnsWhenTheMuxerStalls`, `testQuitWaitHonorsQuitWithoutWaitingAndTheLimit`, `testRecoveryCanBeCanceledAndLeavesTheOriginalUnchanged`.
- ~~Starting a single-destination stream blocked the main thread up to 2 s.~~ `launchStreamerProcess` runs `streamer.start` in a detached task; cancel-during-launch is handled by a generation check. Test: `testStreamStartDoesNotBlockAndCancelDuringLaunchEndsIdle`.
- ~~Update staging folders could be orphaned.~~ `StagedUpdate.removeOrphans` at launch (installed bundle only; prefix + UUID name; only `update.zip`/`StreamShadows.app` inside; symlinks kept). Backups `.StreamShadows-<version>-<UUID>.app` are still kept by design. Test: `testOrphanedUpdateFoldersAreRemovedAndEverythingElseIsKept`.
- ~~A browser layer whose web content process dies stayed frozen.~~ Reloads once per 60 s, then reports. Test: `testBrowserLayerReloadsOnceAfterItsContentProcessDies`.

## Open
1. **Inspector is a custom split view**, not `.inspector(isPresented:)`; toolbar items are not in snapshot renders. Low impact.
2. **`RTMPStreamer.onDestinationFailure` is only used by tests** (route failures reach the UI through `onRouteChange`). Kept as a test hook; not a functional bug.
3. **Cancel Start can still wait on the main actor** in one narrow race: if `stopStream()` is reached after the launch task finished but before it cleared `launchTask`… it cannot (both run on the main actor). Remaining wait: `stopAndWait` at quit runs detached. No known block left; listed so the next cycle re-checks after any change to `RTMPStreamer.start` locking.
4. **Idle CPU of a launched studio without capture permission is ~1–3 %** (compositor and mixer run with no sources). See PERFORMANCE_BASELINE.md. Worth profiling.
5. **Sleep during a live stream** relies on the existing reconnect path. Verified only by unit test of the wake handler, not on real hardware sleep.

## Release blockers observed (not code)
- Downloads are signed with an Apple Development certificate and are not notarized; Gatekeeper blocks first launch (README explains Open Anyway). Developer ID, hardened runtime and notarization are needed for a normal public release.
- `--bundle-ffmpeg` redistributes FFmpeg; its license terms need review before any bundled release.
