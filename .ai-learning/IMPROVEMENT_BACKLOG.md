# Improvement backlog

Ordered by value. Items 1-5 match KNOWN_ISSUES.md.

1. Protect all non-default server addresses in Keychain (credential hygiene for pasted full stream URLs). Add a test with `rtmp://host/app/<key>` asserting nothing key-like reaches `dest_url_*`.
2. Bound the quit path: use `recorder.stopAndWait(timeout:)` or a long but finite wait with a user-visible "Force Quit" in `FinalizingView`; let recovery be cancelled at quit (terminate the repair FFmpeg; the original file is never modified).
3. Remove orphaned `.StreamShadows-update-*` folders on launch (only folders this app created, only when no update is staged).
4. Reload a browser layer once after its web content process terminates.
5. Move `PublishingConnection` listener startup off the main actor or make `startStream` async.
6. Remove or wire `RTMPStreamer.onDestinationFailure`.
7. `AppRelease.request` appends the download one byte at a time from `URLSession.AsyncBytes`; reading in chunks would cut CPU time for the ~4.4 MB archive.
