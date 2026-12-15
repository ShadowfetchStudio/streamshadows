# Design decisions (observed in code and docs)

- **FFmpeg never receives secrets.** Keys, server paths and queries are replaced by equal-length placeholders and swapped in by `RTMPCommandFilter` on a loopback proxy that only accepts the FFmpeg child's socket. As of 3.5, reject login fields in server URLs at validation and at endpoint construction. Support for login-only servers would require a separate protected authentication channel. Preserve stored addresses for editing.
- **Keychain over preferences for anything credential-like**, written after a 400 ms debounce and flushed before streaming and at quit. A failed Keychain write keeps the old value and shows a banner instead of losing data.
- **Staging-then-move for every media file** (`.streamshadows-<UUID>.<ext>` beside the destination), so a replaced file is never truncated and an interrupted take stays recoverable. Since 34dc5e6, a replay staging file is deleted when the muxer fails, because the replay is still in memory and the fragment is not recoverable.
- **Latest-frame mailbox and age-bounded queues** instead of FIFO buffering, so congestion drops stale media instead of adding latency.
- **Per-destination copy workers** in multistream so one slow ingest cannot stall the others.
- **Opt-in, signature-pinned updates** that install only at quit and keep a rollback copy.
- **No third-party Swift dependencies.**

- **Every non-default server address lives in Keychain (2026-12-15, owner approved).** Services such as YouTube keep one persistent key that users sometimes paste into the server field. Preferences hold only a marker. Trade-off accepted: downgrading to 3.1.0 or earlier loses the moved address.

## 3.2.0 flagship UI audit (2026-12-15, Claude)

Gap → fix → how verified. "Snapshot" means `StudioSnapshotTests` images in `docs/images/` regenerated and re-compared; "Render" means `AccessibilityAndSettingsTests` PNGs (light and dark) written with `STREAMSHADOWS_REVIEW_IMAGES`.

Structure and windows
- [x] Settings lived in a sheet (Studio → Workspace/Shortcuts/Updates) → `Settings` scene with a `TabView` of `Form.formStyle(.grouped)` panes (`UI/SettingsView.swift`); those tools and the Appearance quick action now open it (`StreamViewModel.openSettingsHandler`) → `testSettingsToolsOpenTheSettingsWindow`, Render.
- [x] Custom header held navigation buttons → unified window toolbar (`.windowToolbarStyle(.unified)`, `Label` items with `.help`, Studio menu at `.navigation`, primary actions trailing) → built and launched (QA copy); toolbar is not in snapshot renders (NSHostingView has no toolbar).
- [x] Window title/subtitle static → `.navigationSubtitle` shows Live / Recording / source.
- [x] Inspector tab not restored per window → `@SceneStorage("inspectorTab")` (default value ignored so tests and first launch are unaffected).
- [ ] Inspector is a custom split, not `.inspector(isPresented:)`. Kept: it has a resizable width rule and the snapshot suite depends on it; moving needs its own cycle.
- [ ] Main window is one studio, not `NavigationSplitView`: the app is a single-document studio, a sidebar would cost preview space. Deliberate.

Menus and keyboard
- [x] View menu items lived in a custom Studio menu → inspector, mixer, focus, guides, pause preview, reset layout in View (`CommandGroup(before: .toolbar)`).
- [x] No File/Help items → File: Show Recording Library (⌘⇧O), Open Recordings Folder, Show Last Recording in Finder. Help: README, release notes, keyboard shortcuts.
- [x] Library had no delete → Delete key / context menu → Move to Trash with confirmation.
- [ ] ⌘R/⌘N/⌘S not used: established ⌘⇧ shortcuts kept so existing users and global shortcuts stay consistent.

Visual language
- [x] Fixed font sizes (12 places) → text styles; remaining: countdown numeral (56 pt, room-readable) and platform monogram (scales with badge size).
- [x] Decorative gradient and custom blue on the empty preview → plain monitor black and `.secondary` symbol.
- [x] Transport controls → one floating capsule using existing `ControlSurface` (Liquid Glass via `glassEffect` on macOS 26 when Reduce Transparency and Increase Contrast are off; opaque surface otherwise). No glass on content or on glass.
- [x] "SENDING" → "LIVE" (menu bar and pill); red kept only for live/recording/destructive.
- [x] Go Live label forced to white disappeared in an inactive window (found in a real window capture) → let `.borderedProminent` pick the label color (0f47a09).
- [x] Focus toggle animation `.easeInOut` → `.smooth`, still `nil` with Reduce Motion.
- [ ] `StudioStyle.canvas/surface` are custom adaptive grays rather than system backgrounds. Kept: they are neutral, adapt to light/dark, and the snapshot suite and README images depend on them.

States and feedback
- [x] Stop Stream had no confirmation → asks only when live ≥ 10 s (`stopStreamNeedsConfirmation`), message names destinations and says recording continues; setting in Broadcast → `testStopAsksOnlyForABroadcastThatHasBeenLiveForAWhile`.
- [x] Recovery not cancellable → Cancel Recovery button with progress → `testRecoveryCanBeCanceledAndLeavesTheOriginalUnchanged`.
- [x] Quit "Finalizing" had no way out → Quit Without Waiting after 15 s with confirmation that explains recovery.
- [x] Library trash: success banner, plain-language error.

Accessibility
- [x] Transport state spelled out in words for every state (`StreamStatus`) → `testTransportStatesAreAlwaysSpelledOut`.
- [x] Stream button and live timer have explicit labels ("Live for 00:01:05").
- [x] AppKit-backed controls (inspector tabs, capture target) checked for labels → `testKeyStudioControlsHaveAccessibilityLabels`. Limitation: without a running assistive client SwiftUI does not expose its own nodes to an in-process walk, so SwiftUI-only controls cannot be asserted this way.
- [ ] VoiceOver, Full Keyboard Access and Increase Contrast not checked by a person this session.

Decisions
- **Stop confirmation threshold 10 s** so an accidental Go Live can be undone at once, while a real broadcast is protected. Global shortcuts bypass it (documented in Settings).
- **Sleep pauses, wake does not resume.** Resuming on wake could record a lock screen or private content; the banner tells the user how to resume.
- **Quit wait limit 120 s** with user override after 15 s. Recording does not use `+faststart`, so a healthy finalize is seconds; the limit only matters for a stalled volume.
