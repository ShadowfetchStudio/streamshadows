# Session handoff

**[Round 13 · Two local destinations](CRUCIBLE_2026-12-17_R13.md)** · The fault test passed after 865.1 seconds. All nine recovery checks succeeded, with median recovery of 0.8 s and a worst case of 11.1 s after fault removal. Only one route received throttle, reset, stall and refusal events. The healthy route had zero unexpected restarts and stayed live when the other route gave up after 60.5 s. An intentional session restart set up the one-minute retry window. The healthy receiver had one 105 ms video interval. On the disrupted route, within-segment gaps reached 4.4 s for video and 3.84 s for audio. A successful reconnect cannot restore those intervals. These software-encoded local results do not establish performance on a provider or Wi-Fi link.

**[Round 13 opening pass](CRUCIBLE_2026-12-17_R13.md)** · Five optimized tests passed, including routing to missing setup, rejecting an empty encoder, landscape and portrait encoding, native pixel delivery and file metadata preservation. No network broadcast was attempted.

**Round 12 · 3.6.1 build 46** · [Review](CRUCIBLE_2026-12-17_R12.md). A take that replaces an approved recording keeps that file's permissions, ACLs, creation date, Finder tags and other extended attributes again. The software publisher sends capture NV12 straight to x264 with four slice threads, which cut encoder cycles by 9.4% at 720p30 and 14.4% at 1080p60. Late-join audio loss under contention is scheduling pressure: in 4 starved runs every missing sample matched the publisher's stale-block count, and 13 runs at other fixed budgets lost none. The four-thread encoder has not yet run the 600-second loopback. Test real removable media and hot unplug during the final exchange.

**Round 11 · 3.6.1 build 45** · [Review](CRUCIBLE_2026-12-17_R11.md). If a recording volume cannot atomically exchange files, StreamShadows now saves a separate numbered take and returns its actual location. Sparse late-join audio continuity under contention remains open. Test real removable media and hot unplug during the final exchange.

**Round 10 · 3.6.1 build 44** · [Review](CRUCIBLE_2026-12-17_R10.md). The recorder swaps a new take into place in one step and returns any file another app saved there after the check. Volumes that cannot swap files, such as exFAT, still use the earlier replacement. A third save during the swap back can still be lost. The new take no longer inherits the prior take’s permissions or tags. Physical uplink congestion and microphone-enabled teardown remain unverified.

**Round 9 · 3.6.1 build 43** · [Review](CRUCIBLE_2026-12-17_R9.md). The recorder checks for another editor’s changes before replacing an existing take, even when the file size and modification time still match. A change in metadata can also force a retry. Filesystem timestamp precision varies. A concurrent rename after verification can still race replacement. Physical uplink congestion and microphone-enabled teardown remain unverified.

**Round 8 · 3.6.1 build 42** · [Review](CRUCIBLE_2026-12-17_R8.md). Recording finalization now rejects empty files and nonregular paths before replacing a previous take. A nonempty file is not proof of valid video. Replacement can still race a concurrent rename after the check. Microphone-enabled preview teardown and physical uplink congestion remain untested.

**Round 7 · 3.6.1 build 41** · [Review](CRUCIBLE_2026-12-17_R7.md). Build 41 separates startup, encoder and send drops in Performance. The five-minute test covered 12 outputs with 9 frames replaced before encoding. The diagnostics identify pressure. They do not prevent dropped frames. Audio-enabled preview teardown still needs a dedicated test device.

**Round 6 · 3.6.1 build 40** · [Review](CRUCIBLE_2026-12-17_R6.md). All 24 local outputs passed timestamp checks. The software publisher replaced 99 pending frames during the half-hour exercise. Encoder pressure and the earlier audio preview allocation report remain open. Muted slate checks cannot verify microphone teardown or live service behavior.

**Round 5 · 3.6.1 build 40** · [Review](CRUCIBLE_2026-12-16_R5.md). A muted slate no longer starts the microphone session. Unmuting still enables narration when the microphone is enabled and authorized.

[Continuous review](LEARNING_LOOP.md) · Run `python3 -B .ai-learning/loop.py` for the current priorities, evidence and next experiments.

The menu bar now names StreamShadows and includes the broadcast state when present. See [round 4](CRUCIBLE_2026-12-16_R4.md) for the staging checks and open risks.

**StreamShadows 3.6.1 build 39 · source candidate · December 16, 2026.** [Round 4 evidence](CRUCIBLE_2026-12-16_R4.md). Public distribution remains blocked. No change to existing release downloads.

Local MP4 and MOV recordings request one-second keyframes. The staging test now requires a decoded frame before stop as well as the 32 KiB and 4.8 s checks. Build scripts now stage the complete Mac app before replacing the previous output in one filesystem operation. A mismatched bundle identifier stops replacement. Workflow tests now use isolated credential stores for stream keys, server addresses and browser sources.

## 2026-12-16 · Crucible Round 2 certification (branch `crucible/2026-12-16-r2`, not merged)

Executed full 5-pass Crucible Round 2 from `main` (`027b796`, `v3.6.0` build 35) while auditing `/Applications/StreamShadows.app` read-only. Nothing pushed, tagged, published, or installed outside `scratch/crucible-r2/streamshadows`; `CRUCIBLE_2026-12-16.md` preserved untouched. Full report: [CRUCIBLE_2026-12-16_R2.md](CRUCIBLE_2026-12-16_R2.md).

Fixed (`9732ea9`, `6cbd536`): `R2-D1` route/replay unused parent pipe-end closure, weak teardown timers, and nil-consumer `PooledFrameBuffer` recycle; `R2-D2`/`O2` mid-stream ingest reset wording ("Lost connection to the ingest server"); `R2-D3`/`O1` fragmented MP4/MOV `-flush_packets 1` (first fragment on disk cut from >5 s / ~6.5 s to ~4.1 s); `R2-D4`/`O3` 3 s → 10 s receiver bind wait eliminating the CI/release-prep flake; `R2-D5`/`O7` `EphemeralUserDefaults` eliminating all 31 empty test plists per run in `~/Library/Preferences`; plus 4 targeted VoiceOver accessibility refinements (`LibraryView`, `StudioNotices`, `QuickActionsPanel`, `ReleaseUpdater`).

Verification on `6cbd536`: verbatim release CI unit 241/10/0 (52.3 s) and CI media 28/0 (125.5 s); TSan 241/10/0 (0 reports); ASan 241/11/0 (0 errors); bounded 352.3 s 2-dest VT fault soak 4/4 recoveries, 0 clean-route restarts, flat 28.8–29.1 MiB footprint, 0 key leaks across 92 child command lines, 0 decode errors; arm64 release ZIP (`347fbfa87d62e6a52c0eedabcb765dbf3efb6acebb1560ddd42edaa2b7e95175`) + clean-env `--check-encoder` exit 0. Score **83 → 87**, readiness **Conditional** (external gates: Developer ID signing/notarization, GitHub Actions CI run after push, human-only checks, and 4 h/8 h + GPU/energy measurements).

## 2026-12-16 · 3.6.0 (35) release prep (branch `release/3.6.0`, not merged)

Claude prepared the release in the `scratch/release/streamshadows` worktree: Info.plist 3.6.0 (35), the changelog's Unreleased notes moved to `## 3.6.0` (an empty Unreleased heading kept), README What's new, checksum command and first-launch signing note (Apple Development, team MJ53Q33F9P, not notarized), DEVELOPMENT.md version references, Crucible report linked from the README, changelog and QA index. Nothing pushed, tagged, released or installed; `dist/` and `build/` untouched.

The CI unit step passed (236/10/0). The first verbatim CI media step failed one test on the known 3 s receiver wait (see KNOWN_ISSUES, O3); it passed 3 of 3 alone and the full step passed on a rerun. The coordinator treated it as the O3 flake and asked to finish.

Release candidate in the scratch work folder: `StreamShadows-3.6.0-mac-arm64.zip` (4,642,283 bytes), SHA-256 `69157ea6bc4de80d365be4f24d5ebddb26230fad3a73ad2095cb44e626df92b5`, with `.sha256` and an identical `SHA256SUMS`. Apple Development signed (team MJ53Q33F9P), hardened runtime, arm64, not notarized (`spctl` rejects it). The upgrade fixture from the Crucible 3.5.0 candidate passed, so the in-app updater path from 3.5.0 works with this asset name, checksum file and signature. Needs the coordinator: merge, tag `v3.6.0`, publish as Latest, and a CI run.

## 2026-12-16 · Crucible certification (branch `crucible/2026-12-16`, not merged)

Claude ran the five-pass Crucible cycle in a scratch worktree. Nothing pushed, tagged, released or installed in Applications; `dist/` and `build/` untouched; version still 3.5.0 (34). Full report: [CRUCIBLE_2026-12-16.md](CRUCIBLE_2026-12-16.md).

Fixed, each with a regression test: software (x264) start failure "Error muxing a packet" (8c1ce2b, the 3.5 intermittent failure and the red CI media runs); memory footprint growing by the stream bitrate for every RTMP connection (9c6ec88); a hung multistream destination left showing Sending (5df3751); Stop right after Record leaving an unplayable Interrupted take and an error (235a437); the wall-clock CI retry test (7723b18); profiles not saving the reconnect window (fca01cd).

New tools: `scripts/fault-soak.sh` (fault-injection soak, 120 s to 8 h), `RealPipelineStressTests` (`STREAMSHADOWS_STRESS=1`), `FaultProxy`, `scripts/make-qa-app.sh` and `scripts/measure-launch.swift`. See docs/DEVELOPMENT.md.

Release candidate: `scratch/crucible/artifacts/streamshadows/rc-9c6ec88/StreamShadows-3.5.0-mac-arm64.zip`, SHA-256 `9e89889be0795e07156f22cef084f90dc2e3c4505209fde922e92217f760fe11`, Apple Development signed, hardened runtime, not notarized. Installed only into a scratch `INSTALL_DIR`; both copies passed `--check-encoder` from an empty home.

Verification on the final code: default suite 281/19 skipped/0 failed; CI unit 236/10/0 and media 28/0 verbatim; six stress tests pass; Thread and Address Sanitizer clean on the unit and media sets; fault soaks of 30 min and 1 h (two destinations) and 30 min (one destination, x264) with 83 of 83 recoveries. Score 64 → 83, readiness conditional.

Needs the owner: Developer ID Application certificate, `xcrun notarytool store-credentials`, notarize and staple; a CI run after the push; (done 2026-12-16 with the owner's OK: the QA preference domains `…crucible-rc` and `…crucible-base` were removed and copies kept in the Trash); a real outage, real sleep, banners in the signed app and VoiceOver by ear. Open: O1 (MP4 first fragment about 6 s), O2 (reset wording), O3 (fixture timing).

## 2026-12-16 · First batch merged and installed

`improve/first-batch` merged into main at 8d92207 (merge commit, no conflicts). Installed in Applications with `scripts/install.sh` as 3.5.0 (34), Apple Development signed; version unchanged. `dist/` untouched. The previous Applications copy is kept outside the repo at `AI-Workspace/output/app-rollback-2026-12-16/StreamShadows-3.5.0.app`. Nothing pushed, tagged or released.

What the batch adds (details in [FIRST_BATCH_2026-12-15.md](FIRST_BATCH_2026-12-15.md)): a time-based reconnect window (Settings → Broadcast → Keep trying for: 1, 5 (default) or 15 min, or Until I stop) in place of five attempts; per-destination background retry every 15 s for the same window; menu bar states RECONNECTING, OFFLINE, LIVE · RETRYING, LIVE · DEST LOST and REC STOPPED; banners, VoiceOver announcements and an optional sound; CI runs every unit suite except opt-in and media suites.

Needs a person: a real provider outage, Wi-Fi loss and real sleep during a stream; Notification Center banners and the permission prompt in the signed app; announcements heard with VoiceOver running. Product Excellence scores stay unchanged until then.

## 2026-12-15 · Studio 3.5.0

3.5.0 build 34 installed and signed in Applications and dist. App f877b26, tests c7b252f. Preserve dist/rollback-before-3.5.0. Next investigate the two intermittent local mux errors under matched load, profile active capture and check VoiceOver. See [review](REVIEW-3.5.0.md).

## 2026-12-15 · Guided setup

3.4.0 build 33 installed in Applications and dist. Guided setup from aa87c6a. Rollback in dist/rollback-before-3.4.0. Use [the weighted scorecard](PRODUCT_EXCELLENCE.md) for future changes. Continue with controlled idle and accessibility measurements.

## 2026-12-15 · 3.3.0 build 32

Release source 0474168, Settings reference correction 7eea23b. Both active installations matched the signed ZIP. Preserve dist/rollback-before-3.3.0 as private rollback material. No data migration. See [audit](../docs/RELEASE-3.3.0-AUDIT.md) and [release](https://github.com/ShadowfetchStudio/streamshadows/releases/tag/v3.3.0). Follow up on first-launch delay and repeated memory measurements, real assistive technology, physical devices and older macOS. GitHub Actions intentionally skipped for the local release.

## Previous session

**Last session:** 2026-12-15, Claude, flagship upgrade cycle 2 → 3.2.0 (build 31). Committed locally only: nothing pushed, tagged, released or installed. `dist/` untouched; nothing written to /Applications or the Dock.

## Done (commits after bee1ea1)
- cd94580 Keychain service names follow the bundle ID (release app unchanged; QA copies isolated).
- f3a514f Bounded quit (120 s limit, Quit Without Waiting after 15 s), cancellable recovery, off-main stream start, orphaned update cleanup, chunked downloads, browser reload once, sleep/wake handling, stop-confirmation logic. Tests: `LifecycleSafetyTests`.
- ede7776 Library Move to Trash (confirmed) and Cancel Recovery.
- ee70766 Settings scene, unified toolbar, transport bar on `ControlSurface` (Liquid Glass on 26), safe Stop dialog, View/File/Help menus, text styles, `@SceneStorage` inspector tab, accessibility/settings tests, regenerated `docs/images`.
- 6136f04 `scripts/install.sh` (tested only with `INSTALL_DIR` in scratch: fresh install, reinstall swap, refusal of a running copy exit 3, `--force`).
- b45aa63 Version 3.2.0 / 31. a488912 README + CHANGELOG. 0f47a09 Go Live label fix for inactive windows.

## State
- Default suite 227 run, 12 skipped, 0 failed, 0 Swift warnings. Release build 0 warnings.
- Updater asset naming unchanged: `StreamShadows-<v>-mac-arm64.zip`.

## Needs a person
- VoiceOver / Full Keyboard Access / Increase Contrast pass; Liquid Glass look on macOS 26 vs fallback on macOS 14/15 (only macOS 27 host available here).
- Real sleep/wake during a stream and a recording; unplugging a recording drive and quitting.
- Lead installs with `./scripts/install.sh` and updates the Dock.

## Next
See IMPROVEMENT_BACKLOG.md (idle CPU profiling, `.inspector` migration, window captures with toolbar, real-hardware lifecycle checks).
