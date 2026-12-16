# First batch · December 15, 2026

Branch `improve/first-batch`, cut from `feature/studio-35` at 64ddb53. Written in a separate worktree so the 3.5.0 release paperwork on that branch stays untouched. These notes stand in for SESSION_HANDOFF, KNOWN_ISSUES and TEST_HISTORY updates, which had uncommitted edits by another agent; fold them in after merging.

## What changed

1. **Time-based stream reconnect.** `ReconnectBudget` (Models/ReconnectPolicy.swift) replaces `maxReconnectAttempts = 5`. Pauses are 2, 4, 8, then 15 s, and the last pause is clipped so an attempt lands on the deadline. The window starts at the first failure of an outage and resets after 30 s of stable live output, so a flapping link cannot extend it. Settings → Broadcast → Keep trying for: 1 min, 5 min (default), 15 min, Until I stop. Persisted as `reconnectWindow`. Wake restarts the window instead of resetting an attempt count. `StreamState.reconnecting` now carries `givesUpAt: Date?` instead of `maxAttempts`.
2. **Destination background retry.** `OutputRoute.failed()` keeps the three 0.75 s retries, then reports `RouteState.waiting(givesUpAt:)` and retries every 15 s until the same window ends, then `.disconnected`. `RouteRetryTiming` makes the intervals and clock injectable. Every multistream route already has its own copy process and writer behind `DestinationHub`; the tee/FIFO arguments in `buildFFmpegArguments` are only used when `localFLV` is false, which `launch` never does for more than one destination. So per-route retry needed no restart of peers and no subset. `onDestinationFailure` now fires once per outage, when a route enters background retry or disconnects.
3. **Visible drops.** `MenuBarStatus` maps state to RECONNECTING (· REC), OFFLINE (· REC), NO OUTPUT, LIVE · DEST LOST, LIVE · RETRYING, REC STOPPED, REC, PAUSED, REPLAY, SCHEDULED. The menu adds one line describing the problem. The transport pill shows `RECONNECTING · m:ss` and the window subtitle `Reconnecting… (attempt N, gives up in m:ss)`, ticked by a 1 s timer that only runs while reconnecting. `streamDropped` and `recordingDropped` separate failures from validation errors, so a missing stream key never reads as OFFLINE.
4. **Alerts.** `StudioAlert` decides banner, announcement and sound per event; `StudioAlertPosting` is the seam tests replace. `SystemStudioAlerts` posts `UNUserNotificationCenter` banners (only inside a real .app bundle), `AccessibilityNotification.Announcement`, and NSSound "Funk" when `alertSoundEnabled` (default off). Permission is requested on the first Go Live or Record, never at launch. Banners share ids (`stream`, `destination.<platform>`, `recording`) so reconnected replaces reconnecting. One reconnecting alert per outage, not per attempt; destination blips covered by the fast retries stay quiet.
5. **CI.** The unit step now uses `--skip` for PublisherIntegrationTests (own step), EnduranceTests, PerformanceBenchmarkTests and UplinkLatencyTests, so the 11 previously omitted suites run. The owner approved this workflow edit as part of the first batch.

Local recording is a separate `LocalRecorder` encoder. The reconnect paths never touch `recordingState`; tests assert a recording stays active through reconnect and give-up, and the stream-ended alert says the recording keeps going only when one is active.

## Verification

- New `ReconnectAlertTests` (13): budget arithmetic for 5 min (23 attempts, give-up at exactly 300 s), Until I stop over 25 simulated hours, wake and recovery, studio reconnect with an injected clock past seven attempts to give-up, Until I stop after ten simulated hours, reconnected versus went-live announcements, no-auto-reconnect drop, a real `DestinationHub` with one healthy and one failing fake encoder (healthy route reports only `.sending`; the failing one goes stopped → connecting → retrying → waiting ×N → disconnected), menu bar mapping, alert routing and persistence.
- CI unit step command run twice locally: 225 tests, 3 skipped (env-gated), 0 failures each time. Release build with `-warnings-as-errors`: clean. A trial merge with `feature/studio-35` at c6bfdfd also ran the step: 225, 3 skipped, 0 failures.
- Media tests touching routes passed (SoftwareMultistream ×6, IndependentDestinationStopAndRetry, TransientMultistreamDisconnectRecovers, LateMultistreamReceiverJoins). The CI media step (27 tests) failed once in `testSoftwarePublisherDropsExpiredPCMAndKeepsRestartIsolated` under machine load, passed alone and passed 27/27 on rerun. That test does not use reconnect or routes; c7b252f on `feature/studio-35` addresses its fixture timing.

## Unknowns and follow-ups

- Not verified against a real provider outage, Wi-Fi loss, or real sleep. Loopback only.
- Notification banners and the permission prompt were not seen in a signed app; tests run outside an app bundle, where posting is skipped. VoiceOver announcements were not heard with VoiceOver running.
- `swift build --build-tests` fails in this toolchain with "unable to resolve Swift module dependency" for the executable target; `swift test` builds and runs fine. Not investigated or compared with the base commit.
- Studio profiles still save only the reconnect toggle, not the window.
- The "every 15 s" wording is fixed text; it matches `RouteRetryTiming`'s default.
- `docs/images/studio-reconnecting.png` was not regenerated; the snapshot comparison stayed within tolerance.

## Product Excellence note

Judgments, not measurements. Reliability: a five-minute ISP or router outage no longer ends the broadcast at ~44 s, and one bad destination no longer needs a click to come back. Usability: the menu bar and notifications now distinguish reconnecting, ended and degraded states. Accessibility: spoken announcements for the main state changes. Scores pending a hands-on pass with a real outage, Notification Center and VoiceOver; leave the 3.4.0/3.5.0 totals unchanged until then.
