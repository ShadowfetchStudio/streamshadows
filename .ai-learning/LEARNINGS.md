# Learnings

- **Temp-path symlinks change URL equality.** On this Mac (Darwin 27.2.0) `FileManager.contentsOfDirectory(at:)` returned `/private/var/folders/...` for a folder created under `FileManager.default.temporaryDirectory` (`/var/folders/...`). Comparing those URLs with `==` fails. The app already compares by `lastPathComponent`; tests must do the same or resolve symlinks first. `scripts/verify-release-local.sh` sets `STREAMSHADOWS_TEST_DIRECTORY` under `.build/`, which hides this; plain `swift test` uses the system temp folder and exposes it.
- **`swift build --build-tests -c release` followed by `swift test --skip-build` failed** with "unable to resolve Swift module dependency ... 'StreamShadows'" under the Xcode 27.1 build system. Run `swift test -c release` directly (it builds with testability).
- **zsh does not word-split unquoted variables.** When reproducing FFmpeg commands in Bash-tool shells (zsh), use arrays (`extra=(-movflags ...)`; `"${extra[@]}"`).
- **Fake encoders make failure paths testable without media.** A `#!/bin/sh` script that copies stdin to its last argument and exits 1 reproduces a failed or killed muxer deterministically (see `testFailedReplaySaveRemovesItsStagingFile`). `testPreflightRejectsAnExecutableThatProducesNoMedia` uses the same idea.
- **Staging files are user-visible state.** Anything named `.streamshadows-<UUID>.<mp4|mkv|mov>` in the recordings folder is shown by the Library as "Interrupted" and triggers the launch banner. Only leave one behind when it holds recoverable media.
- **Full default suite is about 4 minutes** of wall time on this Mac and spawns many FFmpeg children; run it alone, not alongside other encoder work.
- The test log contains CoreData/Contacts XPC errors (`com.apple.contactsd.persistence`). They come from the host environment, not from StreamShadows, and do not fail tests.
- **Measure a renamed QA copy, never the owner's app.** Since 3.2.0 Keychain service names come from `Bundle.main.bundleIdentifier` (`KeychainStore.appService`). A copy re-signed ad hoc with `CFBundleIdentifier = com.shadowfetch.streamshadows.qa` uses its own preferences domain and Keychain items. Script: scratch `tools/make-qa-app.sh`; launch timing: `tools/measure-launch.swift` (polls `CGWindowListCopyWindowInfo` for the first on-screen window of the PID).
- **`LocalRecorder.finish(timeout:)` + `OneShot`** is the pattern for awaiting a `DispatchGroup` with a deadline without leaking a continuation resume.
- **Fake encoders for stalls:** `#!/bin/sh\nexec sleep 30` as the FFmpeg path reproduces a muxer stuck on a stalled volume.

## Reusable across ShadowCode apps
- **Bounded quit:** reply `.terminateLater`, wait in short steps for finalization, show a panel with "Quit Without Waiting…" after 15 s and a hard limit; leave partial files where the app can recover them next launch.
- **Cancellable child processes:** a small `CommandCancellation` (lock + process + cancelled flag; check before and right after `run()`) makes any `Process`-based job cancellable from the UI and at quit.
- **Safe Stop:** confirm destructive stops only when it matters (here: live ≥ 10 s), never for canceling a pending start; global shortcuts stay immediate; make it a setting.
- **Settings migration:** keep old "settings tool" enum cases, route them to the `Settings` scene through a handler set from `@Environment(\.openSettings)`, so quick actions and tests keep working.
- **State in words:** compute status text in the view model (`StreamStatus`) so it can be unit-tested and color only reinforces it.
- **Liquid Glass with fallback:** one `ViewModifier` that uses `glassEffect` only under `#if compiler(>=6.2)` + `#available(macOS 26, *)` and not with Reduce Transparency/Increase Contrast; opaque surface otherwise.
- **Install script:** stage with `ditto` into the install folder, rename the old bundle to `.previous`, rename the new one into place, delete `.previous` only after success; refuse when `pgrep -f "^<exe>( |$)"` matches unless `--force`.
- **Keychain service from bundle ID** lets QA copies run side by side without touching the owner's secrets.

## 3.5 · December 15, 2026

- Check readiness of a single-accept FFmpeg test receiver through its own listening socket. Connecting to probe it would consume the test connection. Retain the first failure and report repeats independently.
- A Keychain write and a preferences marker can complete separately. Test both orders of interruption, including Reset before editing a previously protected address.
- Coalescing preview updates and parking idle audio are separate from encoder timing. Test static and moving sources. Hold each peak until publication, then decay.
- Sort the recording snapshot once per order. Compare equal result counts over a sequence of queries. Treat folder errors as persistent until a successful rescan.
