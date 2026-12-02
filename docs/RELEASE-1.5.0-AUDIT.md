# StreamShadows 1.5.0 engineering and verification record

## Final release verification

The public ZIP and its SHA-256 file are attached to [v1.5.0](https://github.com/ShadowfetchStudio/streamshadows/releases/tag/v1.5.0). The downloaded executable matched the one running from `/Applications/StreamShadows.app` byte for byte. The ZIP SHA-256 is `4b4d71a7f9e4f8a3c5203a986718d675ff80c728c3c3c847b9bdd00d747b8d3e`.

GitHub verified 46 unit and workflow tests, nine media integration tests, and archive packaging. The [pull request](https://github.com/ShadowfetchStudio/streamshadows/actions/runs/46921518816), [merged commit](https://github.com/ShadowfetchStudio/streamshadows/actions/runs/46923067025) and [release tag](https://github.com/ShadowfetchStudio/streamshadows/actions/runs/46923602661) checks passed.

The installed app also recorded a native Chess window for 70 minutes 58 seconds. The finalized MP4 contained 1920 × 1080 H.264 and 48 kHz stereo AAC. Samples near the beginning and end decoded successfully. The studio finished offline with recording stopped and the original main display selected. All saved preferences matched the pre-upgrade backup except the studio window position and size.

## Starting point

December 2, 2026. The scope is the native macOS screen, game-window and camera broadcast studio. The public main branch, v1.4.0 tag and installed Apple Development–signed build 10 matched. The verified rollback executable SHA-256 is `d61f7fe777d2c1a44b8baf0a3530a83ae4c3b71a4bf7654507bae0818ec83f38`. A strict-signature-verified copy and a validated preferences backup were made before installation. Destination keys stay in the user's Keychain. Recordings remain at their selected locations. The private baseline screenshot and test recording are excluded from source control.

The main workflows are to select a monitor or game window, mix desktop and microphone audio, optionally add a camera, record to disk and publish to one or more destinations. One shared view model drives the window, menu bar and keyboard commands. ScreenCaptureKit and AVFoundation supply frames to the compositor and mixer. A user-supplied FFmpeg consumes bounded PCM/video inputs, encodes and multiplexes the output. Settings use UserDefaults and stream keys use the Keychain. There are no Swift package dependencies, account backend, web views or database migrations.

## Baseline and checkpoints

- The unmodified release suite ran 45 cases. 37 passed, six failed and two opt-in tests skipped. Two graphics tests failed in a terminal without a Metal device, and four hardware encoder cases failed to open VideoToolbox there. The installed graphical app switched between two physical displays and produced a moving 7.55-second 1080p H.264 recording with 48 kHz stereo AAC.
- One empty window-discovery refresh during a broadcast discarded the intended game identity. Selecting an already running but frozen input could return early. A camera stop notification could similarly leave the stopped session selected.
- Cutting one established loopback RTMP receiver produced EOF and disabled that output in two 1.4.0 trials. The healthy receiver and recording continued. Isolating a bounded FIFO recovery change yielded a decodable 7.1-second recovery sample.
- The recorder could report a generic exit line instead of the encoder failure. The built-in Twitch preset used plaintext, and the README download pointed to 1.2.0.
- Preserve macOS 14, bundle identity, entitlements, recording formats and existing user-chosen endpoints. The published release is 1.5.0 build 11. The signed bundle was installed and launched from Applications, and it restored the original permissions and configured destinations.

## Coverage and verification

| Area | Verified result or boundary |
|---|---|
| Window, inspectors and commands | The running studio showed functioning Record, Pause, Resume, Stop and source switching. Sources, Destinations and Output use native controls. Configured destination keys stayed masked. The minimum 900 × 640 light layout and 1220 × 780 dark layout were inspected. The compact mixer label and inspector header were corrected after screenshot review. |
| Source recovery | Tests cover a missing game window returning with a new ID, two ambiguous matches, recycled IDs, explicit retry of a frozen source, stale camera frames and stopped capture sessions. Both physical display selections showed receiving video. A packaged 1080p recording of the Capitalism Lab Wine launcher ran 17.52 s, included pause/resume, and decoded to H.264 with stereo 48 kHz AAC. A fullscreen Space change in the actual game and physical USB hot-plug were not replicated. |
| Rendering | Pixel tests verify Quartz fallback on a host without Metal, portrait/Retina window centering, camera mirroring, orientation, PiP and static preview work. The baseline headless compositor produced one distinct sampled image out of eight. The candidate produced eight. Hidden offline previews stop the render timer. |
| Audio | Nonzero audio, mute boundaries, a known 1 kHz tone across a video gap, fractional 44.1/96 kHz resampling, old microphone data eviction and invalid saved gains are covered. Identical benchmark input on both versions produced identical bytes and tone amplitude. No live microphone was required for these tests. |
| Publishing, storage and diagnostics | Two local receivers verified established disconnect, late join and permanent outage while recording continued. All recording containers decoded. Failure tests check invalid FFmpeg selections, preservation of an old take and a recoverable partial file, split errors, duplicate starts and sensitive log filtering. |
| Performance | One continuous hour delivered H.264/AAC to two receivers while recording. All three files decoded with monotonic decoding timestamps. Publisher input drops were 0.26%. A second hour finalized 171 decodable outputs across 57 sessions. The heavier ten-minute case recorded 2.01% input drops, above the 1% target. See the [QA measurements](QA.md) for conditions and before/after comparisons. |
| Persistence, permission and trust | The installed app loaded its original main display, disabled microphone, mixer gains, two configured destinations, and permission grants. Tests use isolated preferences and synthetic Keychain values. Fresh-install permission prompts and Gatekeeper on a clean Mac remain external checks. |
| Toolchain and release | Swift 6.4/Xcode 27.1 built the arm64 app with macOS 14 minimum. The Xcode graphical session reported 69 tests, 61 passes, eight opt-in skips and zero failures. The headless terminal could not initialize VideoToolbox. Hosted Swift 6.1.2 initially timed out compiling a Matroska header and subsequently crashed during IR generation. The header was split into sequential appends. Swift 6.2.4 also crashed while emitting a compiler-generated reabstraction thunk. Hosted CI now uses the same Xcode 27.1 toolchain as the shipping build. The signed bundle uses the established Apple Development team and a hardened runtime. |
| External services | Public delivery to Twitch, X and YouTube was not exercised. Release validation used isolated loopback traffic and local media. The package uses the configured external FFmpeg. The verification host used 9.0.2. No user-installed encoder was replaced. |

## Security and rollback

New Twitch configurations use RTMPS. Explicitly saved endpoints, including custom or legacy RTMP URLs, are preserved. FFmpeg diagnostics redact the key and its escaped form, and automatic command-line reports are suppressed. Trusted local software able to inspect the running FFmpeg command line can still see publishing destinations and keys. The app uses its existing Keychain namespace, recording locations, bundle identifier and entitlements.

Before replacement the signed 1.4.0 bundle and preferences were backed up privately and validated. To roll back, stop active outputs, quit StreamShadows and replace the app with the backed-up copy. Restore the preferences backup only if needed. The upgrade includes no database migration. The original Keychain entries and media files are independent of the app bundle.

The README screenshots use the product’s genuine views and synthetic scene data. Captures showing the real desktop and the local test recordings remain private. See the [pull request](https://github.com/ShadowfetchStudio/streamshadows/pull/3), [CI runs](https://github.com/ShadowfetchStudio/streamshadows/actions/workflows/macos.yml) and [release page](https://github.com/ShadowfetchStudio/streamshadows/releases).
