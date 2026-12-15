# Test history

All runs: `swift test -c release --scratch-path <scratch>` on Darwin 27.2.0, Xcode 27.1, Swift 6.4, FFmpeg/ffprobe from `~/.local/bin`, default environment (no `STREAMSHADOWS_*` opt-ins, system temp folder).

| Date | Commit | Executed | Skipped | Failed | Swift warnings | Wall time |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| 2026-12-15 | 841c555 (3.1.0 baseline) | 208 | 12 | 1 | 0 | 3 min 57 s |
| 2026-12-15 | 34dc5e6 (after fixes) | 209 | 12 | 0 | 0 | 3 min 15 s |
| 2026-12-15 | 964c2a2 + 3.1.1 version bump | 210 | 12 | 0 | 0 | 4 min 07 s |

Baseline failure: `Studio3Tests.testRecoverInterruptedMultiTrackRecordingsInEveryContainer` (XCTUnwrap at line 455). Cause: the scanned URL had the temp-folder symlink resolved (`/private/var/...`), so `==` against the test-built `/var/...` URL failed. This was a test defect, not an app defect, and it is hidden when `STREAMSHADOWS_TEST_DIRECTORY` points to a non-symlinked folder, as `verify-release-local.sh` does. Fixed in 2e338df.

Skipped by default (opt-in): testCameraCaptureSchedulingBenchmark, testDecodedLoopbackLatency, testEnduranceMixedMedia, testEnduranceMovingRecording, testExtendedMatrix, testMutedOfflineMixerCost, testSoftwareDecodedLoopbackLatency, testSoftwarePresetMatrix, testPublicUpdateMatchesApprovedVersion, testUpgradeFixtureReplacesOnlyTestCopyAndKeepsPreviousBundle, testLatencyStaysBoundedOnCongestedUplink, testPublisherRestartAfterCongestion.

Not run in this session: `STREAMSHADOWS_STRESS=1` suite, endurance/soak runs, uplink latency script, `verify-release-local.sh` (it writes `dist/`), signed-app and upgrade fixtures, Swift Testing (the target has 0 Swift Testing tests).

New test: `Studio3Tests.testFailedReplaySaveRemovesItsStagingFile` failed before the fix (staging file present, Library listed it) and passes after it.
