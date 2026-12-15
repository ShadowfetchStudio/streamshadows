# Design decisions (observed in code and docs)

- **FFmpeg never receives secrets.** Keys, server paths and queries are replaced by equal-length placeholders and swapped in by `RTMPCommandFilter` on a loopback proxy that only accepts the FFmpeg child's socket. Login user info in custom URLs is the documented exception (README).
- **Keychain over preferences for anything credential-like**, written after a 400 ms debounce and flushed before streaming and at quit. A failed Keychain write keeps the old value and shows a banner instead of losing data.
- **Staging-then-move for every media file** (`.streamshadows-<UUID>.<ext>` beside the destination), so a replaced file is never truncated and an interrupted take stays recoverable. Since 34dc5e6, a replay staging file is deleted when the muxer fails, because the replay is still in memory and the fragment is not recoverable.
- **Latest-frame mailbox and age-bounded queues** instead of FIFO buffering, so congestion drops stale media instead of adding latency.
- **Per-destination copy workers** in multistream so one slow ingest cannot stall the others.
- **Opt-in, signature-pinned updates** that install only at quit and keep a rollback copy.
- **No third-party Swift dependencies.**

- **Every non-default server address lives in Keychain (2026-12-15, owner approved).** Services such as YouTube keep one persistent key that users sometimes paste into the server field. Preferences hold only a marker. Trade-off accepted: downgrading to 3.1.0 or earlier loses the moved address.
