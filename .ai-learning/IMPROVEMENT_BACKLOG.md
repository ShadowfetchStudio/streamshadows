# Improvement backlog

Ordered by value. Updated 2026-12-15 after 3.2.0.

Done in 3.2.0: bounded quit, cancellable recovery, off-main stream start, orphaned update cleanup, browser reload, chunked update download (`AppRelease.collect`), Settings window, toolbar, safe stop, sleep/wake, Library trash, install script.

1. Profile idle CPU with no capture sources (compositor/mixer timers) and stop rendering when there is nothing to show.
2. Move the inspector to `.inspector(isPresented:)` and add `ImageRenderer`/window captures that include the toolbar.
3. Real-hardware checks: sleep/wake during a stream and a recording; unplugging a recording drive mid-take; VoiceOver pass over the transport bar and mixer.
4. Remove or document `RTMPStreamer.onDestinationFailure` as test-only API.
5. Prune old updater backups (`.StreamShadows-<version>-<UUID>.app`), keeping the newest.
6. Developer ID signing and notarization (owner decision).
