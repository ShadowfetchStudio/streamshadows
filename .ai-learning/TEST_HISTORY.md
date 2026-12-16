# Test history

## 2026-12-16 · First batch merged (8d92207)

CI unit step (`swift test -c release --skip '(^|\.)(PublisherIntegrationTests|EnduranceTests|PerformanceBenchmarkTests|UplinkLatencyTests)/'`): 225 tests, 3 skipped (env-gated), 0 failures, 42 s. CI media step (`PublisherIntegrationTests` filter from macos.yml), run alone: 27 tests, 0 failures, 122 s. Both on the merged main, scratch build path, Darwin 27.2.0. The builder's branch runs (225/3/0 twice, 13 new `ReconnectAlertTests`, one load-related media failure in `testSoftwarePublisherDropsExpiredPCMAndKeepsRestartIsolated` that passed on rerun) are in [FIRST_BATCH_2026-12-15.md](FIRST_BATCH_2026-12-15.md).

## 2026-12-15 · Studio 3.5.0

135 focused tests passed. Two early matrix failures and an audio fixture failure are detailed in the [review](REVIEW-3.5.0.md). Ten isolated restart passes and four consecutive matrix passes. Final signed local extended suite passed 256 tests with no skips in 945.55 s. Installed first window 429 ms with muted slate and input overrides, then clean quit. Both copies passed hardware and software encoder checks.

## 2026-12-15 · Guided setup

3.4.0 passed 241 extended tests locally in 878.44 s including signed update rehearsal, 28 visual references and two new regression tests. Secure editor focus verified on a fresh QA profile. Installed first window measured 0.81 s. See [evidence](PRODUCT_EXCELLENCE.md).

## 3.3.0 build 32 · 2026-12-15

239 extended tests passed in 4353.05 s with no skips. Mixed media passed in 3603.8 s across 57 cycles. A subsequent Settings test fixture correction affected only two reference images and test code. Nine snapshot and accessibility tests passed again. Both installed bundles passed signature, hardware and software encoder checks. See [review](../docs/RELEASE-3.3.0-AUDIT.md) for environment, latency, exact hashes, before and after measurements and limits.

## Earlier runs

All runs: `swift test -c release --scratch-path <scratch>` on Darwin 27.2.0, Xcode 27.1, Swift 6.4, FFmpeg/ffprobe from `~/.local/bin`, default environment (no `STREAMSHADOWS_*` opt-ins, system temp folder).

| Date | Commit | Executed | Skipped | Failed | Swift warnings | Wall time |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| 2026-12-15 | 841c555 (3.1.0 baseline) | 208 | 12 | 1 | 0 | 3 min 57 s |
| 2026-12-15 | 34dc5e6 (after fixes) | 209 | 12 | 0 | 0 | 3 min 15 s |
| 2026-12-15 | 964c2a2 + 3.1.1 version bump | 210 | 12 | 0 | 0 | 4 min 07 s |
| 2026-12-15 | bee1ea1 (3.2.0 cycle baseline, cold build) | 210 | 12 | 0 | 0 | 5 min 13 s |
| 2026-12-15 | a488912 (3.2.0) | 227 | 12 | 0 | 0 | 3 min 54 s |

Baseline failure: `Studio3Tests.testRecoverInterruptedMultiTrackRecordingsInEveryContainer` (XCTUnwrap at line 455). Cause: the scanned URL had the temp-folder symlink resolved (`/private/var/...`), so `==` against the test-built `/var/...` URL failed. This was a test defect, not an app defect, and it is hidden when `STREAMSHADOWS_TEST_DIRECTORY` points to a non-symlinked folder, as `verify-release-local.sh` does. Fixed in 2e338df.

Skipped by default (opt-in): testCameraCaptureSchedulingBenchmark, testDecodedLoopbackLatency, testEnduranceMixedMedia, testEnduranceMovingRecording, testExtendedMatrix, testMutedOfflineMixerCost, testSoftwareDecodedLoopbackLatency, testSoftwarePresetMatrix, testPublicUpdateMatchesApprovedVersion, testUpgradeFixtureReplacesOnlyTestCopyAndKeepsPreviousBundle, testLatencyStaysBoundedOnCongestedUplink, testPublisherRestartAfterCongestion.

Not run in this session: `STREAMSHADOWS_STRESS=1` suite, endurance/soak runs, uplink latency script, `verify-release-local.sh` (it writes `dist/`), signed-app and upgrade fixtures, Swift Testing (the target has 0 Swift Testing tests).

New test: `Studio3Tests.testFailedReplaySaveRemovesItsStagingFile` failed before the fix (staging file present, Library listed it) and passes after it.

## 3.2.0 cycle
New tests (17): `LifecycleSafetyTests` (12: stalled-muxer finish, quit wait limit and Quit Without Waiting, recovery cancel, canceled command never starts, orphaned update folders, chunked download limit, browser reload, off-main stream start with cancel during launch, stop confirmation, sleep pause and wake banner, wake reconnect budget, Move to Trash) and `AccessibilityAndSettingsTests` (5: AppKit-backed control labels, transport text for every state, meter dB labels, Settings routing, Settings panes render light/dark).
After a488912 only `0f47a09` changed code (removed a forced white label); `StudioSnapshotTests` and `AccessibilityAndSettingsTests` were re-run on it (9 run, 0 failed). The full suite was not re-run after that one-line change.
Snapshot images in `docs/images/` were regenerated with `UPDATE_STUDIO_IMAGES=1` and then compared again without it (pass).
Runtime messages in the log that are not failures: CoreData/Contacts XPC (host), "Accessing a SceneStorage value outside of being installed" (ContentView rendered outside an app scene in tests).
Not run: `STREAMSHADOWS_STRESS=1`, endurance, uplink latency, `verify-release-local.sh`, signed-app/upgrade fixtures.
