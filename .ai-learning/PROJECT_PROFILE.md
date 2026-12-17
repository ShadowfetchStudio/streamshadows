# Project profile

**Round 12 · 3.6.1 build 46** · [Review](CRUCIBLE_2026-12-17_R12.md). A take that replaces an approved recording keeps that file's permissions, ACLs, creation date, Finder tags and other extended attributes again. The software publisher sends capture NV12 straight to x264 with four slice threads, which cut encoder cycles by 9.4% at 720p30 and 14.4% at 1080p60.

**Round 11 · 3.6.1 build 45** · [Review](CRUCIBLE_2026-12-17_R11.md). If a recording volume cannot atomically exchange files, StreamShadows now saves a separate numbered take and returns its actual location.

**Round 10 · 3.6.1 build 44** · [Review](CRUCIBLE_2026-12-17_R10.md). The recorder swaps a new take into place in one step and returns any file another app saved there after the check.

**Round 9 · 3.6.1 build 43** · [Review](CRUCIBLE_2026-12-17_R9.md). The recorder checks for another editor’s changes before replacing an existing take, even when the file size and modification time still match.

**Round 8 · 3.6.1 build 42** · [Review](CRUCIBLE_2026-12-17_R8.md). Recording finalization now rejects empty files and nonregular paths before replacing a previous take.

**Round 7 · 3.6.1 build 41** · [Review](CRUCIBLE_2026-12-17_R7.md). Build 41 separates startup, encoder and send drops in Performance. The five-minute test covered 12 outputs with 9 frames replaced before encoding.

**Round 6 · 3.6.1 build 40** · [Review](CRUCIBLE_2026-12-17_R6.md). All 24 local outputs passed timestamp checks. The software publisher replaced 99 pending frames during the half-hour exercise.

**Round 5 · 3.6.1 build 40** · [Review](CRUCIBLE_2026-12-16_R5.md). A muted slate no longer starts the microphone session. Unmuting still enables narration when the microphone is enabled and authorized.

The menu bar now names StreamShadows and includes the broadcast state when present. See [round 4](CRUCIBLE_2026-12-16_R4.md) for the staging checks and open risks.

**StreamShadows 3.6.1 build 39 · source candidate · December 16, 2026.** [Round 4 evidence](CRUCIBLE_2026-12-16_R4.md). Public distribution remains blocked. No change to existing release downloads.

- **Product:** StreamShadows, a native macOS recording and livestreaming studio (screen, window, camera, slate, layered scenes) for Apple silicon, macOS 14+.
- **Version at last check:** 3.6.1 (build 39). See SESSION_HANDOFF.md and CRUCIBLE_2026-12-16_R2.md.
- **Language/build:** Swift 6 package (`swift-tools-version: 6.0`), one executable target `StreamShadows` and one XCTest target `StreamShadowsTests`. No external Swift package dependencies. About 23k lines of Swift.
- **Toolchain verified:** Xcode 27.1, Swift 6.4 (swiftlang-6.4.0.34.1), macOS SDK 27.0, arm64.
- **Runtime dependency:** an external FFmpeg (with ffprobe for tests). Found via custom path, app bundle, `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin`, then `PATH`.
- **Remote:** GitHub `ShadowfetchStudio/streamshadows`, branch `main`. CI: `.github/workflows/macos.yml` (do not edit without the owner).
- **Distribution:** ZIP of an Apple Development-signed app (team `MJ53Q33F9P`), not notarized. MIT License. Updater asset name: `StreamShadows-<version>-mac-arm64.zip`.

## Commands

| Purpose | Command |
| --- | --- |
| Full default suite (what CI subsets) | `swift test -c release` |
| Keep build output out of the repo | add `--scratch-path <dir>` |
| Debug app bundle | `./scripts/build-app.sh debug` (writes `dist/`) |
| Install to /Applications (or `INSTALL_DIR`) | `./scripts/install.sh [--force]` |
| Release bundle / package | `./scripts/build-app.sh release`, `./scripts/package-release.sh vX.Y.Z` |
| Signed release rehearsal | `./scripts/verify-release-local.sh [--extended]` (writes `dist/` and `.build/release-checks`) |
| Uplink latency model | `./scripts/measure-uplink-latency.sh <runs> <seconds> <profile> <encoder> <preset>` |

Opt-in suites are gated by environment variables: `STREAMSHADOWS_STRESS`, `STREAMSHADOWS_ENDURANCE_SECONDS`, `STREAMSHADOWS_MOTION_BENCHMARK`, `STREAMSHADOWS_UPLINK*`, `STREAMSHADOWS_VERIFY_GITHUB_VERSION`, `STREAMSHADOWS_TEST_OLD_APP`, `UPDATE_STUDIO_IMAGES`. `STREAMSHADOWS_TEST_DIRECTORY` chooses where synthetic media is written.

`dist/` may hold the owner's working app. Do not overwrite it unless asked; set `STREAMSHADOWS_DIST_DIR` to stage elsewhere.

Keychain services are named after the running bundle ID (`KeychainStore.appService`): `<bundle id>`, `<bundle id>.ingest`, `<bundle id>.browser`. For the release app that is unchanged (`com.shadowfetch.streamshadows…`).
