# Session handoff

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
