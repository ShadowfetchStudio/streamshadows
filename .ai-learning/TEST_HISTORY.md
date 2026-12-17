# Test history

**[Round 13 · Two local destinations](CRUCIBLE_2026-12-17_R13.md)** · The fault test passed after 865.1 seconds. All nine recovery checks succeeded, with median recovery of 0.8 s and a worst case of 11.1 s after fault removal. Only one route received throttle, reset, stall and refusal events. The healthy route had zero unexpected restarts and stayed live when the other route gave up after 60.5 s. An intentional session restart set up the one-minute retry window. The 857.606 s local recording decoded with 25,728 video and 40,201 audio packets. Maximum timestamp intervals were 34 ms for video and 22 ms for audio. Across 58 samples the largest reported test process footprint was 38.0 MiB and the largest aggregate child footprint was 132.4 MiB. The final sample reported 43 dropped frames. Child processes changed during recovery, so their sampled CPU seconds cannot establish total family CPU or a speedup.

**[Round 13 opening pass](CRUCIBLE_2026-12-17_R13.md)** · Five optimized tests passed, including routing to missing setup, rejecting an empty encoder, landscape and portrait encoding, native pixel delivery and file metadata preservation. No network broadcast was attempted.

**Round 12 · 3.6.1 build 46** · [Review](CRUCIBLE_2026-12-17_R12.md). The release suite ran 294 tests with 19 skips and no failures on the first run. Seventeen late-join runs at four fixed CPU budgets checked both receivers. The new metadata test failed 5 assertions before the fix and passes after it.

**Round 11 · 3.6.1 build 45** · [Review](CRUCIBLE_2026-12-17_R11.md). The release suite completed with 292 tests, 19 skips and no failures on rerun. The unsupported-volume case was injected on local storage. The ten-minute software loopback test is recorded separately in the workspace report.

**Round 10 · 3.6.1 build 44** · [Review](CRUCIBLE_2026-12-17_R10.md). The release suite ran 291 tests with 19 skips and zero failures. The 600-second mixed-media run used 100-second target sessions with MP4, MKV and MOV. All 18 checked timelines had zero decode timestamp errors.

**Round 9 · 3.6.1 build 43** · [Review](CRUCIBLE_2026-12-17_R9.md). The release suite ran 290 tests with 19 skips and zero failures. The 600-second mixed-media run used 100-second target sessions with MP4, MKV and MOV. All 18 checked timelines had zero decode timestamp errors.

**Round 8 · 3.6.1 build 42** · [Review](CRUCIBLE_2026-12-17_R8.md). The release suite reported 289 tests with 19 skips and zero failures. The additional 600-second soak used 100-second target sessions with MP4, MKV and MOV. All 18 checked timelines had zero decode timestamp errors.

**Round 7 · 3.6.1 build 41** · [Review](CRUCIBLE_2026-12-17_R7.md). The release suite reported 288 tests, 19 skips and zero failures. Regression cases cover zero pressure, startup only, each bottleneck and mixed pressure. A blocked encoder replaced five queued pictures as expected. The additional mixed-media exercise used 300 seconds and 85-second sessions. All checked decode timestamps increased.

**Round 6 · 3.6.1 build 40** · [Review](CRUCIBLE_2026-12-17_R6.md). The release suite reported 287 tests, 19 skipped and zero failures. The separate endurance run used STREAMSHADOWS_ENDURANCE_SECONDS=1800 and STREAMSHADOWS_ENDURANCE_SESSION_SECONDS=200. The isolated muted slate showed 53 controls at normal size and 51 at compact size with no missing accessible names. One leak scan found zero in the sampled app process.

**Round 5 · 3.6.1 build 40** · [Review](CRUCIBLE_2026-12-16_R5.md). A muted slate no longer starts the microphone session. Unmuting still enables narration when the microphone is enabled and authorized.

The menu bar now names StreamShadows and includes the broadcast state when present. See [round 4](CRUCIBLE_2026-12-16_R4.md) for the staging checks and open risks.

**StreamShadows 3.6.1 build 39 · source candidate · December 16, 2026.** [Round 4 evidence](CRUCIBLE_2026-12-16_R4.md). Public distribution remains blocked. No change to existing release downloads.

Local MP4 and MOV recordings request one-second keyframes. The staging test now requires a decoded frame before stop as well as the 32 KiB and 4.8 s checks. Run `swift scripts/promote.swift --test` to repeat publication checks. The 1,000-swap trial and rejection cases passed.

## 2026-12-16 · 3.6.0 (35) release prep (branch `release/3.6.0`)

Commit 80032c0 (app code as 9c6ec88, version 3.6.0 / 35). Scratch build path, `STREAMSHADOWS_TEST_DIRECTORY` in scratch, `heavy.lock`, other agents loading the machine.

| Run | Executed | Skipped | Failed | Time | Load at start |
| --- | ---: | ---: | ---: | --- | --- |
| CI unit step (macos.yml line 32, verbatim) | 236 | 10 | 0 | 45 s (105 s with build) | 6.6 |
| CI media step (macos.yml line 34 filter, verbatim) | 28 | 0 | 1 test, 2 assertions: `testSoftwareMultistreamRecoversWhenReceiverStartsLate`, "Local FFmpeg receiver did not start listening for X (Twitter)" (3 s fixture wait) | 120 s | about 7 |
| That test alone, three runs | 1 each | 0 | 0, 0, 0 | 10–11 s each | 21 → 13 |
| CI media step rerun (verbatim) | 28 | 0 | 0 | 127 s | 13 |
| `testUpgradeFixture` (Crucible 3.5.0 candidate → 3.6.0 ZIP) and `testReleaseValidation…` | 2 | 0 | 0 | 0.3 s | 9 |

0 compiler warnings in the unit-step log and in the full release builds (`build-app.sh release`, 26.6 s; `install.sh` into a scratch `INSTALL_DIR`). The ZIP's app passed `codesign --verify --deep --strict` and the updater's team and identifier requirement after both `unzip -q` and `ditto -x -k`, with the executable identical to the build. Both the ZIP copy and the scratch install passed `--check-encoder` from an empty home. A `rel360` QA copy opened its window in 499 ms from an empty home and quit cleanly (perf.lock, load about 10); its preference domain was deleted afterwards. The unit step left 31 empty 42-byte test preference files in `~/Library/Preferences` (O7); not removed.

## 2026-12-16 · Crucible certification (branch `crucible/2026-12-16`)

Full results, logs and method are in [CRUCIBLE_2026-12-16.md](CRUCIBLE_2026-12-16.md). Darwin 27.2.0, Xcode 27.1, Swift 6.4, FFmpeg 9.0.2, scratch build paths, `STREAMSHADOWS_TEST_DIRECTORY` in scratch, other agents loading the machine (load 4–7).

| Run | Commit | Executed | Skipped | Failed | Time |
| --- | --- | ---: | ---: | ---: | --- |
| Default suite, start of cycle | 7723b18 | 270 | 12 | 1 test, 2 assertions (O3, receiver wait at load 6.4; 3/3 alone) | 200 s |
| Default suite `swift test -c release` | 9c6ec88 | 281 | 19 | 0 | 208 s |
| CI unit step (macos.yml, verbatim) | 9c6ec88 | 236 | 10 | 0 | 44 s |
| CI media step (macos.yml filter, verbatim) | 9c6ec88 | 28 | 0 | 0 | 125 s |
| Thread Sanitizer, CI unit set (debug) | 9c6ec88 | 236 | 10 | 0 (0 reports) | 98 s |
| Thread Sanitizer, CI media filter | 423e530 | 28 | 0 | 0 (0 reports) | 141 s |
| Address Sanitizer, CI unit set | 423e530 | 236 | 11 | 0 (0 errors) | 59 s |
| Address Sanitizer, CI media filter | 423e530 | 28 | 0 | 0 (0 errors) | 132 s |
| `RealPipelineStressTests` (`STREAMSHADOWS_STRESS=1`) | 9c6ec88 | 6 | 0 | 0 | 162 s |
| Fault soak, 30 min, 2 destinations, VideoToolbox | 9a45569 | 1 | 0 | 0 | 1,905 s |
| Fault soak, 1 h, 2 destinations, VideoToolbox | 9c6ec88 | 1 | 0 | 0 | 3,683 s |
| Fault soak, 30 min, 1 destination, x264 | 423e530 | 1 | 0 | 0 | 1,900 s |

New tests: `FaultSoakTests` (opt-in), `RealPipelineStressTests` (six, opt-in), `testSoftwareEncoderStartsWhenItsFirstPictureIsLate`, `testRTMPCommandFilterKeepsMemoryFlatOverALongStream`, `testStalledRouteRestartsWhileFFmpegKeepsPrintingTheSameFrameCount`, `testStopBeforeAnyPictureDiscardsTheTakeButKeepsOneWithSound`, `testRecordThenImmediateStopReturnsQuietlyToIdle`; extended `testProfilesKeepFramingAndReplaySettingsAndLoadOldProfileFormat`; `testFailedDestinationRetriesInBackgroundWithoutDisturbingItsPeer` now uses a stepped clock. Each fix's test failed without the fix (red/green logs in the report). The first ASan run failed only the new memory test, whose malloc totals ASan's quarantine inflates; it now skips under ASan (423e530).

The 19 default skips: the 12 earlier opt-in tests, the soak and the six stress tests.

Soaks: 83 injected faults recovered, 0 failed. Test-process footprint +979 MiB/h in the 30 min run before the D2 fix, +8.3 MiB/h in the 1 h run after it (O6), −0.95 MiB/h in the x264 run. All three recordings decoded with 0 errors and no missing frames. 0 key leaks in 1,631 child command lines.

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
