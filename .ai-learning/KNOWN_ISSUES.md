# Known issues (open)

Ranked by user impact. Evidence is file:line at commit 34dc5e6.

1. **Server addresses that embed a stream key in the path are stored in plain preferences.** `StreamDestinationConfig.needsProtectedServerStorage` (`Models/StreamModels.swift:70-78`) moves only addresses with `@`, `?`, `#` or no path to Keychain. A pasted full stream URL such as `rtmp://host/app/<key>` is saved verbatim under `dest_url_<platform>` (`ViewModels/DestinationChanges.swift:95`) and is not in `urlSecretsToRedact`. Proposed fix: protect every non-default server address (the launch migration in `loadDestinations` already moves values to Keychain). Needs an owner decision because it changes rollback behavior.
2. **Quitting can wait without a bound for the recorder.** `StreamViewModel.shutdown()` awaits `recorder.finish()` (`ViewModels/StreamViewModel.swift:520`, `Services/LocalRecorder.swift:544-549`), which has no timeout. A recorder FFmpeg stuck on a stalled network volume keeps the app in "Finalizing" indefinitely. `stopAndWait(timeout:)` exists but is not used there. Quitting also awaits an in-progress recovery, which can run for up to 600 s (`Services/RecordingLibrary.swift:162`).
3. **Starting a single-destination stream blocks the main thread up to 2 s** while the loopback listener becomes ready (`Services/PublishingConnection.swift:47`), called from `startStream()` on the main actor. Normally milliseconds.
4. **Update staging folders can be orphaned.** `StagedUpdate.extract` creates `.StreamShadows-update-<UUID>` beside the app (`Services/ReleaseUpdater.swift:113`). It is removed on cancel or at quit, but a crash between staging and quit leaves a full app copy in `/Applications`. Backups `.StreamShadows-<version>-<UUID>.app` are kept by design and also accumulate.
5. **A browser layer whose web content process dies stays frozen.** `BrowserSource.webViewWebContentProcessDidTerminate` reports an error but never reloads (`Services/StudioLayers.swift:231-234`).
6. **`RTMPStreamer.onDestinationFailure` is not wired in the app** (only tests use it); route failures reach the UI through `onRouteChange`. Dead API, not a functional bug.

## Release blockers observed (not code)

- No LICENSE file in the repository.
- Downloads are signed with an Apple Development certificate and are not notarized; Gatekeeper may block first launch (stated in README and the 3.1.0 audit). Developer ID signing, hardened runtime and notarization are required for a normal public release.
- `--bundle-ffmpeg` redistributes FFmpeg; its license terms (LGPL/GPL depending on build) need review before any bundled release.
