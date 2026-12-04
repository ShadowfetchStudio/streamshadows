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

An explicit FFmpeg path must point to an executable file. Clear the path to resume automatic discovery in app resources, common installation directories and the process PATH. Finder-launched apps can have a different PATH from a shell. **Output → FFmpeg Engine** displays the executable StreamShadows will use. For RTMPS the publisher honors an inherited `SSL_CERT_FILE` or `SSL_CERT_DIR` and otherwise uses the system CA bundle when readable.

## Source map

| Area | Implementation |
| --- | --- |
| App lifecycle, menu bar, keyboard commands | `StreamShadowsApp.swift` |
| Studio, inspector, meters and mixer | `UI/ContentView.swift`, `UI/StudioStyle.swift`, `UI/Components/` |
| Source selection, permissions, destination settings and transport state | `ViewModels/StreamViewModel.swift`, `Models/StreamModels.swift` |
| Screen, camera, microphone and composition | `Services/CaptureManager.swift`, `Services/FrameCompositor.swift`, `Services/AudioMixer.swift` |
| Capture timing and FFmpeg inputs | `Services/TimestampedCapture.swift`, `Services/RawCaptureInputs.swift` |
| Streaming, recording, credential storage | `Services/RTMPStreamer.swift`, `Services/LocalRecorder.swift`, `Services/KeychainStore.swift` |

Source paths are relative to `Sources/StreamShadows/`. Preferences persist under `com.shadowfetch.streamshadows`. Stream keys are stored in the user's macOS Keychain and redacted from encoder diagnostics. During a broadcast FFmpeg receives the destination URL and stream key as process arguments. Local tools with permission to inspect the running encoder can read those arguments. Select a trusted executable and omit process listings from shared diagnostics. A release build should retain the bundle identifier and signing identity so an update can continue using the existing configuration.

## Settings and rollback

For deployment, quit the old app after any recording has finished. Keep a copy of the old signed bundle and export its preferences to a private folder, e.g. `defaults export com.shadowfetch.streamshadows /path/to/private/StreamShadows.plist`. Treat that file as confidential because older versions stored custom ingest URLs in it. Never put it in an issue, support log, or Git repository.

On first launch, 2.1 migrates customized ingest addresses to the existing macOS Keychain service. Built-in defaults need no migration. If Keychain rejects the write, the old value remains recoverable and the app reports a warning. Existing stream keys retain their accounts. To roll back to 2.0, quit 2.1, restore the original signed app, and import the saved preferences with `defaults import com.shadowfetch.streamshadows /path/to/private/StreamShadows.plist`. Reopen the app and check Sources and Destinations before broadcasting. The old binary reads custom ingest addresses from its preference domain.

## Verification

```bash
swift test -c release
STREAMSHADOWS_STRESS=1 swift test -c release
```

The extended suite uses synthetic frames and audio, local RTMP receivers, ffprobe and the hardware and software H.264 encoders. Run it serially on an idle Apple silicon Mac. The Actions workflow runs deterministic tests and selected software encoder tests on a hosted macOS runner, then verifies an ad-hoc-signed archive. Capture permissions, physical USB devices, external ingest and Gatekeeper assessment require separate checks. Opt into the repeatable software-encoder soak by setting `STREAMSHADOWS_ENDURANCE_SECONDS` and filtering on `testEnduranceMixedMedia`. Use a test destination for a platform preview. The app’s Sending state confirms encoder activity.

## Sign and package

`Resources/Info.plist` holds the marketing version, build number, identifier and deployment minimum. For a new version, update both version fields and add its heading to `CHANGELOG.md`. Keep the README download button pointed at the latest release.

```bash
./scripts/build-app.sh release
./scripts/package-release.sh v2.1.0
(cd dist && shasum -a 256 -c StreamShadows-2.1.0-mac-arm64.zip.sha256)
codesign -dv --verbose=4 dist/StreamShadows.app
```

The build selects an Apple Development identity when available and falls back to an ad-hoc signature for local testing. Set `CODESIGN_IDENTITY` to select a specific signing identity or to `-` for CI. Public packaging requires the established Apple signing team and bundle identifier. For a local ad-hoc or CI fixture, use `./scripts/package-release.sh --allow-adhoc`. Check the authority and team before attaching an archive to a public release. The packaging script verifies arm64, bundle metadata, code signing and the extracted executable before emitting the archive and its checksum in `dist/`. The Git tag must match the bundle version. Attach the ZIP and its checksum to that release and identify the actual signing and notarization status in its notes.

Standard builds use the user's installed FFmpeg. For a controlled environment, `./scripts/build-app.sh release --bundle-ffmpeg` embeds and signs the executable currently on PATH. Dynamically linked builds still need their matching libraries. Review FFmpeg build configuration and license terms before redistributing a bundled binary.

Apple Development signing and Developer ID distribution serve different workflows. For a notarized public build, obtain a Developer ID Application certificate, use hardened runtime and secure timestamps, submit the signed build with notarytool, staple and validate the ticket, then recreate the final ZIP and checksum. [Apple notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

## Maintenance references

- On December 2, 2026, upstream listed FFmpeg 9.1 Gauss as its newest stable series and 9.0.3 as the latest 9.0 maintenance release. The release audit used the machine's existing FFmpeg 9.0.2. Review fixes and rerun the media checks when upgrading the external binary. [FFmpeg downloads](https://ffmpeg.org/download.html) · [Security advisories](https://ffmpeg.org/security.html)
- The FFmpeg FIFO muxer defines retry limits, recovery delays and handling of failed outputs. [FIFO options](https://ffmpeg.org/ffmpeg-formats.html#fifo)
- Check API availability before raising deployment requirements. [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit) · [Swift releases](https://www.swift.org/install/)
- Verify toolchain changes against the hosted macOS image and the Swift package manifest. [macOS runner inventory](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md)

### Reproducing the 2.1 latency checks

On Apple silicon with FFmpeg and ffprobe on PATH, the first command compares healthy, paced and recovered software encoding. The second times the opaque window compositor. The pacing fixture uses Python 3 solely during testing. The distributed app does not need Python.

```sh
STREAMSHADOWS_STRESS=1 swift test -c release --filter testSoftwareDecoded
STREAMSHADOWS_COMPOSITOR_BENCHMARK=1 swift test -c release --filter testFullWindowCompositorServiceTime
swift test -c release --filter testMixerBoundsTheAgeOfBothLiveInputsAfterAStall
```

For an offline spot check of the complete packaged binary, use **Output → Local latency check**. See the [release audit](RELEASE-2.1.0-AUDIT.md) for the exact workloads, comparison conditions and coverage limits.

The live publisher sends packed NV12 video and timestamped 48 kHz stereo PCM through separate FFmpeg inputs. The audio-only Matroska stream uses the source sample clock before queue eviction. When backpressure displaces an older chunk from the six waiting slots, FFmpeg inserts silence at the missing interval. This preserves the timing of the next audible samples. The publisher timestamps video at its input before expensive filtering and encoding. Local recording retains its combined Matroska stream and anchors continuous PCM sample timing to the start of each unpaused segment. The disconnect regression suspends a local encoder, restores it, decodes the recovered flash and tone, and checks their timing.
