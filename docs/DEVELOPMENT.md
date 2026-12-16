# Developing StreamShadows

## Build and run

Use an Apple silicon Mac, Xcode 27.1 with Swift 6.4 and the macOS SDK, and FFmpeg with AAC, VideoToolbox, libx264, RTMP and TLS support. Install ffprobe with FFmpeg for the media tests. The project targets macOS 14, uses system frameworks, and declares no external Swift package dependencies.

```bash
swift --version
ffmpeg -version
ffprobe -version
./scripts/build-app.sh debug
open dist/StreamShadows.app
```

An explicit FFmpeg path must point to an executable file. Clear the path to resume automatic discovery in app resources, common installation directories and the process PATH. Finder-launched apps can have a different PATH from a shell. **Output → FFmpeg Engine** displays the executable StreamShadows will use. Network.framework handles RTMPS with the system’s default server trust and hostname verification.

## Source map

| Area | Implementation |
| --- | --- |
| App lifecycle, menu bar, keyboard commands | `StreamShadowsApp.swift` |
| Studio, inspector, meters and mixer | `UI/ContentView.swift`, `UI/StudioStyle.swift`, `UI/Components/` |
| Workspace, preview guides and commands | `ViewModels/StudioWorkspace.swift`, `ViewModels/QuickActions.swift`, `UI/Components/QuickActionsPanel.swift` |
| Preview editing and camera placement | `UI/Components/PreviewDragArea.swift`, `UI/Components/CameraPlacement.swift`, `UI/Components/LayerCanvas.swift`, `ViewModels/LayerHistory.swift` |
| Source selection, permissions, destination settings and transport state | `ViewModels/StreamViewModel.swift`, `Models/StreamModels.swift` |
| Screen, camera, microphone and composition | `Services/CaptureManager.swift`, `Services/FrameCompositor.swift`, `Services/AudioMixer.swift` |
| Capture timing and FFmpeg inputs | `Services/TimestampedCapture.swift`, `Services/RawCaptureInputs.swift` |
| Streaming, hardware encoding, recording, credential storage | `Services/RTMPStreamer.swift`, `Services/VideoToolboxEncoder.swift`, `Services/LocalRecorder.swift`, `Services/KeychainStore.swift` |
| Scene layers, profiles and shortcuts | `Services/StudioLayers.swift`, `ViewModels/SceneManagement.swift`, `ViewModels/StudioProfiles.swift`, `Services/GlobalShortcuts.swift` |
| Recording, publishing and destination state | `ViewModels/RecordingSession.swift`, `ViewModels/PublishingSession.swift`, `ViewModels/DestinationChanges.swift` |
| Shared encoded output, replay and retries | `Services/FLVStream.swift`, `Services/DestinationHub.swift`, `Services/PublishingEndpoint.swift`, `Services/ReplayBuffer.swift` |
| Recording recovery and update verification | `Services/RecordingLibrary.swift`, `Services/ReleaseUpdater.swift` |
| Live latency control (age-bounded send queue, uplink congestion control, audio clock) | `Services/LiveSendQueue.swift` |

Source paths are relative to `Sources/StreamShadows/`. Preferences persist under `com.shadowfetch.streamshadows`. Stream keys are stored in the user's macOS Keychain and redacted from encoder diagnostics. Each worker connects to a loopback listener restricted to the launched FFmpeg process. `PublishingConnection` checks the parent and child socket ports against the child PID before opening the remote connection. `RTMPCommandFilter` replaces equal-length AMF fields in outbound RTMP commands. Stream keys, server paths and queries stay out of process arguments. The model and publishing endpoint both reject embedded URL login credentials. Select a trusted executable and omit process listings from shared diagnostics. A release build should retain the bundle identifier and signing identity so an update can continue using the existing configuration.

## Verification

```bash
swift test -c release
STREAMSHADOWS_STRESS=1 swift test -c release
```

Measure stream latency through a modeled congested uplink (local relay and receiver only):

```bash
./scripts/measure-uplink-latency.sh 3 90 congested h264_videotoolbox 1080p30
./scripts/measure-uplink-latency.sh 1 60 steady libx264 1080p30
```

Each run prints median, p95, max and the last 10-second window, and writes a JSON report to `.build/uplink-latency/`. On a healthy build the last window stays close to the first. A delay that grows across windows means a buffer is not being bounded. The [2.3.0 audit](RELEASE-2.3.0-AUDIT.md) describes the method and its limits.

The extended suite uses synthetic frames and audio, local RTMP receivers, ffprobe and the hardware and software H.264 encoders. Run it serially on an idle Apple silicon Mac. The Actions workflow runs deterministic tests and selected software encoder tests on a hosted macOS runner, then verifies an ad-hoc-signed archive. Capture permissions, physical USB devices, external ingest and Gatekeeper assessment require separate checks. Opt into the repeatable software-encoder soak by setting `STREAMSHADOWS_ENDURANCE_SECONDS` and filtering on `testEnduranceMixedMedia`. Use `STREAMSHADOWS_ENDURANCE_SECONDS=3600` for an hour of repeated connections and recordings. Set both `STREAMSHADOWS_ENDURANCE_SECONDS=720` and `STREAMSHADOWS_ENDURANCE_SESSION_SECONDS=720` for one continuous 12-minute session. Each test uses local listeners with timeouts, so run the sessions separately from other media tests and builds. `testHardwareReplayAcceptsAudioAfterStartupDelay` delays audio for 245 ms on a real VideoToolbox replay, then decodes both tracks. Use a test destination for a platform preview. The app’s Sending state confirms encoder activity.

`RealPipelineStressTests` (with `STREAMSHADOWS_STRESS=1`) drives the real view model, encoders and FFmpeg into a local receiver through `FaultProxy`, a loopback proxy that can throttle, stall, reset or refuse the publisher. It covers rapid Go Live, Stop, Record and Pause presses (`STREAMSHADOWS_STRESS_SEED` replays an order), a silent uplink, sleep and wake through their handlers, and a recording volume that fills. The volume test only runs when `STREAMSHADOWS_SMALL_VOLUME` names a mounted disk image of 2 GB or less, and it refuses any larger volume:

```bash
hdiutil create -size 400m -fs HFS+ -volname SSFill /tmp/ss-fill.dmg
diskutil image attach --mountOptions nobrowse --mountPoint /tmp/ss-fill /tmp/ss-fill.dmg
STREAMSHADOWS_STRESS=1 STREAMSHADOWS_SMALL_VOLUME=/tmp/ss-fill swift test -c release --filter RealPipelineStressTests
diskutil eject /tmp/ss-fill
```

`FaultSoakTests` repeats a fault cycle for `STREAMSHADOWS_FAULT_SOAK_SECONDS` (120 to 28,800): 90 s clean, 45 s throttled to 120 KB/s, a reset, a 25 s stall, and 40 s of refused connections, plus one run of a one-minute reconnect window against a longer outage. `STREAMSHADOWS_FAULT_SOAK_OUTPUTS=2` adds a clean second destination that must never restart, and `STREAMSHADOWS_FAULT_SOAK_ENCODER=x264` switches to the software encoder. It records MKV throughout, then decodes the take, and checks that no child command line, preference or message holds the stream key. Events and a 15-second resource and telemetry CSV go to `ss-fault-soak-*` in the test directory. Judge memory by the footprint columns, not RSS: bytes that are allocated but no longer touched are compressed, so RSS can stay flat while the footprint grows. One hour writes about 2.3 GB. The proxy bounds its receive window to 64 KB. A loopback socket otherwise buffers megabytes and hides a stall from the publisher's send queue. Run soaks one at a time, away from other media tests.

### Building the tests without running them

`swift build -c release --build-tests` fails with "unable to resolve Swift module dependency" for `StreamShadows`. Release builds turn off testability, and the tests use `@testable import`. `swift test -c release` enables it for you. To build the tests alone, use `swift build --build-tests` (debug) or `swift build -c release --build-tests -Xswiftc -enable-testing`.

### Studio 3 checks

For a full signed build on the release Mac, run `./scripts/verify-release-local.sh --extended`. It verifies the signed app, ZIP, checksum and build inputs. It launches the extracted executable with `--check-encoder`, then runs the full test suite with preset, motion, short endurance and constrained-uplink tests enabled. It does not upload files or trigger GitHub Actions. Reports go under `.build/release-checks`. Set `STREAMSHADOWS_TEST_DIRECTORY` to choose the volume for synthetic media.

The `--check-encoder` command runs before SwiftUI starts and uses an automatically detected FFmpeg executable. It runs the same local H.264/AAC test as Studio → Preflight, once each for VideoToolbox and software x264 at 720p30. The command exits unsuccessfully if either fails. It skips app preferences, Keychain, capture devices and network destinations.

Set `STREAMSHADOWS_DIST_DIR` to stage the app, ZIP and checksum away from your usual `dist/` build. The build, packaging and verification scripts honor the same directory. With a previous signed release in `dist/`, verification checks its archive and checksum, then uses a temporary copy to rehearse upgrading. It determines the previous version from the ordered headings in `CHANGELOG.md`. Set `STREAMSHADOWS_TEST_OLD_APP` to exercise a specific signed bundle instead.

To verify the public download after publishing, run `STREAMSHADOWS_VERIFY_GITHUB_VERSION=3.6.0 swift test -c release --filter testPublicUpdateMatchesApprovedVersion`. This opt-in test downloads the GitHub ZIP, verifies its digest, checksum file, bundle ID, signature and version, and removes the staged copy. It never replaces an installed app.

`swift test -c release --filter StudioSnapshotTests` renders 28 reference views of the studio into offscreen windows, normalizes backing scale and compares the full window and 16 regions with the committed PNGs. After intentional changes run `UPDATE_STUDIO_IMAGES=1 swift test -c release --filter testGenerateStudioScreenshots`, inspect the changed images and rerun with the variable unset. Keep fixture values synthetic.

`swift test -c release --filter StudioExperienceTests` exercises command search with a native field editor, camera drops and repeated layer drags with AppKit mouse events, guide persistence, PNG output, profile migration, replay trimming, scheduling and library filters. The capture suite also checks actual camera pixels against the preview hit targets in landscape and portrait.

Keep the guide overlay and editing controls outside `FrameCompositor`. The clean frame is shared with preview export. The camera uses the compositor's rounded pixel bounds, flipped to SwiftUI's top-left coordinate system. Layer positions are normalized within the space left after accounting for the rendered artwork. Save undo entries only for the open editor. Reset them on scene changes and on changes to browser-layer membership so an undo cannot resurrect an address removed from Keychain.

The primary process produces local FLV for multistream. The app fans out complete H.264 and AAC tags. A new copy-only worker receives the FLV header, codec configuration and the next keyframe. Its queue and timeout are independent of all other workers. The single-destination path samples the remote socket by port pair so unrelated traffic and the local FFmpeg socket do not affect bitrate control. A separate, opt-in replay encoder uses the same parser and holds keyframe groups in memory.

The media tests read packet timestamps with ffprobe. Each `TIMELINE` line gives the latest presentation time plus duration for H.264 and AAC. Non-increasing decode timestamps on either track fail the check. For a continuous source, compare the audio and video end times to check drift. The live video frame count divided by nominal frame rate measures frame coverage, which can fall during load or source interruptions.

For a standalone upgrade rehearsal, point `STREAMSHADOWS_TEST_OLD_APP` at a signed older bundle and `STREAMSHADOWS_TEST_NEW_ZIP` at the 3.6.0 archive, then run `swift test -c release --filter testUpgradeFixture`. The test copies the older app to a temporary folder, verifies the replacement against the version in `Resources/Info.plist` and validates both the rollback copy and the original bundle.

## Hardware pacing and diagnostics

The hardware encoder disables frame reordering. FFmpeg’s `setts=ts=PTS` bitstream filter keeps decode and presentation timestamps equal when copying H.264 into FLV. Without this filter, repeatedly adding the rounded frame duration can accumulate drift at 30 and 60 fps. Use an FFmpeg build with the setts filter.

For one VideoToolbox destination the serial writer tracks a common media deadline. After a blocked write, its schedule allows 4% catch-up and 15 ms of timing tolerance. It leaves deferred packets in the age-bounded queue and rechecks their age and session on wake. TCP backlog is an estimate from socket bytes and the encoder target. Queue jitter smooths the absolute change between successive estimates. Send pace measures recent video timestamp progress at the pipe. Platform receipt and playback have additional timing effects.

Run `./scripts/measure-uplink-latency.sh 1 34 congested h264_videotoolbox 1080p30` to compare two upload dips. Repeat with `STREAMSHADOWS_UPLINK_MODE=balanced` and use the steady profile for a control. The receiver measures video DTS advancement in a rolling one-second window, maximum PTS/DTS difference, delivery counts and decoded delay. `STREAMSHADOWS_UPLINK_VERBOSE=1` adds local pace, queue and bitrate changes to the test log. Run `STREAMSHADOWS_UPLINK_RESTART=1 swift test -c release --filter testPublisherRestartAfterCongestion` for the session reset check.

### Repeated congestion

The single-destination hardware controller treats a reduction within 20 seconds of an increase as a failed attempt. It requires 30 calm seconds before another increase. A second reduction within 10 seconds requires at least 20 calm seconds. After a failed attempt or closely spaced cuts ending in moderate pressure, the controller holds increases above 85% of the rate that just failed. It can still reduce bitrate during the hold. After 90 seconds from the reduction, it can try a 5% increase and observe it for 20 seconds. A new publisher session starts with a fresh controller.

Run `STREAMSHADOWS_UPLINK_VERBOSE=1 ./scripts/measure-uplink-latency.sh 1 180 congested h264_videotoolbox 1080p30` to cover twelve dips and the smaller retry. Compare the length of `videoKbpsSteps` minus the initial target, dropped frames, and delay across ten-second windows. Decoder startup can shift the delay for an entire run. The connection report counts changes between telemetry samples and skips the reset to the preset on reconnect.

## Slow-peer regression

Run `./scripts/measure-uplink-latency.sh 1 30 slowPeer h264_videotoolbox 720p30` to decode a healthy RTMP receiver while a second local receiver falls behind. Compare marker count and p95 decoded delay, alongside telemetry. This exercises multistream isolation. Use the single-destination congested profile to verify shared-queue backoff independently.

## Software publisher timing

The app sends NV12 frames and 48 kHz stereo PCM to FFmpeg through one streaming Matroska input. Both tracks carry capture times on the same monotonic clock. A capture interruption leaves a timestamp gap. The encoder can resume at the next frame without generating duplicate video or accumulating silence. A bounded queue discards expired PCM before starting another packet. The writer finishes an in-progress packet to preserve the container framing. A five-second startup check reports an encoder that never consumes its input header.

To check recovery, run the sparse-video, interruption and late-join tests together. They decode the received media and check elapsed timestamps, frame delivery and audio coverage.

```sh
swift test -c release --filter 'PublisherIntegrationTests/testSoftwareMultistream'
```

## Local recording audio timing

The mixer assigns a capture time to each 20 ms PCM block. A late callback can deliver several blocks close together. The recorder must map those capture times onto the recording timeline, including across pause and resume. Validate the decoded audio against the mixer's samples and their timestamps. Total file duration alone can hide a stretched silent interval. [Build 24 recording audit](RELEASE-2.6.1-AUDIT.md)

## Upgrade and rollback

Quit after finalizing any active recording or stream. Keep a copy of the signed app and a private export of the preferences domain. Capture and recording locations are unchanged. The app uses the existing stream-key Keychain service and a separate `com.shadowfetch.streamshadows.ingest` service for private server addresses. Older versions cannot resolve the new server-address marker. To roll back, quit, restore the previous signed app and import its matching preferences export before launching. Retain or re-enter changes made since that backup. Treat preference backups from older versions as sensitive.

## Sign and package

`Resources/Info.plist` holds the marketing version, build number, identifier and deployment minimum. For a new version, update both version fields and add its heading to `CHANGELOG.md`. Keep the README download button pointed at the latest release.

```bash
./scripts/build-app.sh release
./scripts/package-release.sh v3.6.0
(cd dist && shasum -a 256 -c StreamShadows-3.6.0-mac-arm64.zip.sha256)
codesign -dv --verbose=4 dist/StreamShadows.app
```

The build selects an Apple Development identity when available and falls back to an ad-hoc signature for local testing. Set `CODESIGN_IDENTITY` to select a specific signing identity or to `-` for CI. Public packaging requires the established Apple signing team and bundle identifier. For a local ad-hoc or CI fixture, use `./scripts/package-release.sh --allow-adhoc`. Check the authority and team before attaching an archive to a public release. The packaging script verifies arm64, bundle metadata, code signing and the extracted executable before emitting the archive and its checksum in `dist/`. The Git tag must match the bundle version. Attach the ZIP and its checksum to that release and identify the actual signing and notarization status in its notes.

Standard builds use the user's installed FFmpeg. For a controlled environment, `./scripts/build-app.sh release --bundle-ffmpeg` embeds and signs the executable currently on PATH. Dynamically linked builds still need their matching libraries. Review FFmpeg build configuration and license terms before redistributing a bundled binary.

Apple Development signing and Developer ID distribution serve different workflows. For a notarized public build, obtain a Developer ID Application certificate, use hardened runtime and secure timestamps, submit the signed build with notarytool, staple and validate the ticket, then recreate the final ZIP and checksum. [Apple notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

## Maintenance references

- On December 2, 2026, upstream listed FFmpeg 9.1 Gauss as its newest stable series and 9.0.3 as the latest 9.0 maintenance release. The release audit used the machine's existing FFmpeg 9.0.2. Review fixes and rerun the media checks when upgrading the external binary. [FFmpeg downloads](https://ffmpeg.org/download.html) · [Security advisories](https://ffmpeg.org/security.html)
- The publisher follows the [FFmpeg RTMP client](https://github.com/FFmpeg/FFmpeg/blob/master/libavformat/rtmpproto.c) and its [chunk writer](https://github.com/FFmpeg/FFmpeg/blob/master/libavformat/rtmppkt.c). The loopback checks verify the application name and publish key in addition to decoding the media.
- Check API availability before raising deployment requirements. [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit) · [Swift releases](https://www.swift.org/install/)
- Verify toolchain changes against the hosted macOS image and the Swift package manifest. [macOS runner inventory](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md)
