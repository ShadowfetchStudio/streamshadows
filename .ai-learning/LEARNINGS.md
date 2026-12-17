# Learnings

**Round 12 · 3.6.1 build 46** · [Review](CRUCIBLE_2026-12-17_R12.md). A take that replaces an approved recording keeps that file's permissions, ACLs, creation date, Finder tags and other extended attributes again. The software publisher sends capture NV12 straight to x264 with four slice threads, which cut encoder cycles by 9.4% at 720p30 and 14.4% at 1080p60. Starved late-join runs lost only audio the publisher counted as stale.

**Round 11 · 3.6.1 build 45** · [Review](CRUCIBLE_2026-12-17_R11.md). If a recording volume cannot atomically exchange files, StreamShadows now saves a separate numbered take and returns its actual location.

**Round 10 · 3.6.1 build 44** · [Review](CRUCIBLE_2026-12-17_R10.md). The recorder swaps a new take into place in one step and returns any file another app saved there after the check.

**Round 9 · 3.6.1 build 43** · [Review](CRUCIBLE_2026-12-17_R9.md). The recorder checks for another editor’s changes before replacing an existing take, even when the file size and modification time still match.

**Round 8 · 3.6.1 build 42** · [Review](CRUCIBLE_2026-12-17_R8.md). Recording finalization now rejects empty files and nonregular paths before replacing a previous take.

**Round 7 · 3.6.1 build 41** · [Review](CRUCIBLE_2026-12-17_R7.md). Build 41 separates startup, encoder and send drops in Performance. The five-minute test covered 12 outputs with 9 frames replaced before encoding.

**Round 6 · 3.6.1 build 40** · [Review](CRUCIBLE_2026-12-17_R6.md). All 24 local outputs passed timestamp checks. The software publisher replaced 99 pending frames during the half-hour exercise.

**Round 5 · 3.6.1 build 40** · [Review](CRUCIBLE_2026-12-16_R5.md). A muted slate no longer starts the microphone session. Unmuting still enables narration when the microphone is enabled and authorized.

[Continuous review](LEARNING_LOOP.md) · Run `python3 -B .ai-learning/loop.py` for the current priorities, evidence and next experiments.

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

## Crucible 2026-12-16

- **FLV rejects any packet whose DTS is below the first packet it wrote.** On the software path FFmpeg interleaves timestamped Matroska with `-max_interleave_delta 50000`, so whichever stream reaches the muxer first sets the floor. A slow first x264 picture let 22 ms-offset audio through first, and the picture at 0 ms then failed with "Error muxing a packet". Frames that arrive while FFmpeg reads the Matroska header replace each other in the one-slot mailbox, so the first written picture can also land late. The fix writes 100 ms of silent PCM before the first picture and shifts both streams by that amount. Reproduce with a wrapper that sets `rc-lookahead=20` and a 1 s pause before the first frame (`testSoftwareEncoderStartsWhenItsFirstPictureIsLate`).
- **A test that measures a retry window in wall time fails on a hosted runner.** Launching real processes can take most of a 1 s window there. Inject the clock that `RouteRetryTiming` reads and step it per failure, then wait on state with a generous wall bound.
- **Loopback hides stalls from the publisher.** A loopback receiver auto-tunes its receive window to megabytes, so the publisher's send queue (`SocketBacklog`) stays empty while the stalled peer holds the bytes. A real path keeps unacknowledged bytes in the sender's queue. `FaultProxy` sets `SO_RCVBUF` to 64 KB on its listener. With it, a silent uplink is detected in about 17 s (2 s of backlog plus the 15 s progress watchdog). Without it, a 25 s stall went unnoticed.
- **`startRecording()` opens a modal save panel by default.** `askRecordingLocationOnRecord` defaults to true. Headless tests must set it to false, or `runModal` blocks the main actor and shows a panel on the desktop.
- **The aurora slate compresses to a small fraction of the nominal bitrate.** A disk-space test cannot rely on the recording itself to fill a volume in reasonable time. Fill it with a second writer.
- **`swift build -c release --build-tests` fails by design.** Release builds disable testability and the tests use `@testable import`. Add `-Xswiftc -enable-testing`, build debug, or let `swift test` build.
- **`hdiutil attach -mountpoint` was denied in this environment.** `diskutil image attach --mountOptions nobrowse --mountPoint <dir> <image>` mounted the same image inside the workspace.
- **FFmpeg 7 and later print their stats line on a timer, even while the muxer is blocked.** A watchdog that treats any stats line as progress never fires on a hung connection. Count progress only when `frame=` advances, as `RTMPStreamer` already did and `RouteWriter` now does.
- **An empty-take check needs both streams.** A take stopped before its first picture can still hold useful sound. Discard only when no picture arrived and less than two seconds of audio did; otherwise keep it for recovery.
- **`Data.removeFirst(n)` does not free memory.** It only moves the start of a slice; the bytes before it stay allocated and later appends grow the same buffer. A parse buffer that appends input and removes consumed bytes from the front must use `removeSubrange` (which compacts) or copy the remainder. A 20-line standalone check showed 600 MiB held after 600 MiB passed through with `removeFirst`, and 2 MiB with `removeSubrange`.
- **Report memory footprint, not only RSS, in endurance runs.** Bytes that are allocated but never touched again are compressed, so RSS stays flat while `phys_footprint` climbs. The filter leak above went unnoticed in the earlier hour-long run for that reason, and because that run replaced its connections about every minute. Keep at least one connection up for the whole soak.
