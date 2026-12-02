# StreamShadows 1.5.0 engineering and verification record

## Starting point

December 2, 2026. The scope is the native macOS screen, game-window and camera broadcast studio. The public main branch, v1.4.0 tag and installed Apple Development–signed build 10 matched. The verified rollback executable SHA-256 is `d61f7fe777d2c1a44b8baf0a3530a83ae4c3b71a4bf7654507bae0818ec83f38`. A strict-signature-verified copy and a validated preferences backup were made before installation. Destination keys stay in the user's Keychain. Recordings remain at their selected locations. The private baseline screenshot and test recording are excluded from source control.

The main workflows are to select a monitor or game window, mix desktop and microphone audio, optionally add a camera, record to disk and publish to one or more destinations. One shared view model drives the window, menu bar and keyboard commands. ScreenCaptureKit and AVFoundation supply frames to the compositor and mixer. A user-supplied FFmpeg consumes bounded PCM/video inputs, encodes and multiplexes the output. Settings use UserDefaults and stream keys use the Keychain. There are no Swift package dependencies, account backend, web views or database migrations.

## Baseline and checkpoints

- The unmodified release suite ran 45 cases. 37 passed, six failed and two opt-in tests skipped. Two graphics tests failed in a terminal without a Metal device, and four hardware encoder cases failed to open VideoToolbox there. The installed graphical app switched between two physical displays and produced a moving 7.55-second 1080p H.264 recording with 48 kHz stereo AAC.
- One empty window-discovery refresh during a broadcast discarded the intended game identity. Selecting an already running but frozen input could return early. A camera stop notification could similarly leave the stopped session selected.
- Cutting one established loopback RTMP receiver produced EOF and disabled that output in two 1.4.0 trials. The healthy receiver and recording continued. Isolating a bounded FIFO recovery change yielded a decodable 7.1-second recovery sample.
- The recorder could report a generic exit line instead of the encoder failure. The built-in Twitch preset used plaintext, and the README download pointed to 1.2.0.
- Preserve macOS 14, bundle identity, entitlements, recording formats and existing user-chosen endpoints. The release candidate is 1.5.0 build 11. Per-component tests, failure handling and integration are in progress.

## Coverage and evidence

| Area | Review and acceptance evidence |
|---|---|
| Window, menu bar, app menus and keyboard commands | Check startup, window reopening, source switching, Record/Pause/Resume/Stop, contextual recovery and inactive status. Inspect compact and regular window sizes and both appearances. |
| Sources and permissions | Exercise display and window selection and retry, camera and microphone stop notifications, rapid input changes and source identity across empty and ambiguous discovery. Avoid OS-wide permission resets. |
| Preview and compositor | Verify aspect fit, Retina padding, screen and camera-only images, PiP, pixel output, preview throttling and deterministic output when a Metal device is unavailable. |
| Mixer and audio device input | Verify gains, mute and delayed mic eviction, gate, silence, format conversion, sample budget and continuity over repeated input buffers. |
| Destinations, validation and diagnostics | Verify presets and persisted custom URLs, sensitive-field masking, Keychain abstraction, redaction and FFmpeg argument construction with synthetic credentials. |
| Publisher, local recorder and media pipes | Exercise single and simultaneous outputs, established disconnect, retries, pause, finalization and disk error paths with disposable media and loopback receivers. Compare decoded samples. |
| Performance and endurance | Record baseline/candidate hardware, workload, duration, CPU, RSS, output size, drops and decoding. Separate hardware encoder availability by launch context. See QA record. |
| Persistence, helpers and lifecycle | Inspect settings, first run, upgrade restore, sleep assertion lifetime, event observer teardown, timer cancellation and cleanup of encoder children and temporary files. |
| Build, distribution and docs | Verify deployment target, build and signing requirements, release ZIP integrity, PR/checks, public release, installed executable and rollback. Record independent limitations explicitly. |

## Security boundaries

The app can capture user-approved screens, cameras and microphones, invoke a configured local encoder, write chosen recordings and connect to configured servers. The recording destination and selected encoder must be trusted by the user. Test media and destination keys are disposable. Secret values, private desktop captures and local preferences never belong in the release. No public broadcast is required for validation.
