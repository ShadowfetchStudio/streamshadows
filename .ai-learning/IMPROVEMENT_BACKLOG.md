# Improvement backlog

**Round 12 · 3.6.1 build 46** · [Review](CRUCIBLE_2026-12-17_R12.md). Run the 600-second two-receiver loopback on build 46 and compare family CPU, drops and child peak memory. Time the go-live and recording jobs on an isolated test copy.

**Round 11 · 3.6.1 build 45** · [Review](CRUCIBLE_2026-12-17_R11.md). Repeat late joins at a fixed CPU budget with a generated reference tone. Compare decoded coverage on both receivers and check pitch, missing samples and timestamps.

**Round 10 · 3.6.1 build 44** · [Review](CRUCIBLE_2026-12-17_R10.md). Repeat the concurrent rename on an exFAT volume and confirm the fallback keeps the other save. Keep the take recoverable when the volume cannot swap.

**Round 9 · 3.6.1 build 43** · [Review](CRUCIBLE_2026-12-17_R9.md). Test a second writer on removable storage during a split and inspect both outputs. Keep the other edit intact and confirm a retry can choose a new destination.

**Round 8 · 3.6.1 build 42** · [Review](CRUCIBLE_2026-12-17_R8.md). Interrupt the encoder during a split and decode both halves while the healthy receiver continues. Preserve the prior take and report any gaps or audio drift.

**Round 7 · 3.6.1 build 41** · [Review](CRUCIBLE_2026-12-17_R7.md). Throttle one route and compare the reported stage with the other receiver and local recording. Keep latency bounded and ensure pause and restart leave no stale counters.

**Round 6 · 3.6.1 build 40** · [Review](CRUCIBLE_2026-12-17_R6.md). Repeat with a throttled receiver and measure end-to-end latency independently on both routes. Keep the pending queue bounded and require current frames on the unaffected route.

**Round 5 · 3.6.1 build 40** · [Review](CRUCIBLE_2026-12-16_R5.md). [Five follow-up experiments](LEARNING_LOOP.md) include a decision check for each pass. Publisher drops and the earlier audio-enabled preview allocation report remain open.

[Continuous review](LEARNING_LOOP.md) · Run `python3 -B .ai-learning/loop.py` for the current priorities, evidence and next experiments.

Ordered by value. Updated 2026-12-15 for 3.5.0. See [the review](REVIEW-3.5.0.md) for measured changes.

Done in 3.2.0: bounded quit, cancellable recovery, off-main stream start, orphaned update cleanup, browser reload, chunked update download (`AppRelease.collect`), Settings window, toolbar, safe stop, sleep/wake, Library trash, install script.

1. Repeat the static slate benchmark under active capture and monitor actual energy and GPU use. Static preview and silent offline mixer clocks now park.
2. Move the inspector to `.inspector(isPresented:)` and add `ImageRenderer`/window captures that include the toolbar.
3. Real-hardware checks: sleep/wake during a stream and a recording; unplugging a recording drive mid-take; VoiceOver pass over the transport bar and mixer.
4. Remove or document `RTMPStreamer.onDestinationFailure` as test-only API.
5. Prune old updater backups (`.StreamShadows-<version>-<UUID>.app`), keeping the newest.
6. Developer ID signing and notarization (owner decision).
7. From Crucible 2026-12-16: write the first MP4 fragment sooner (O1, about 6.5 s now; try `-frag_duration` or flushing the first fragment) and recheck with the volume stress test.
8. Word a mid-stream reset as a lost connection, not "Could not connect" (O2).
9. Run the 4 h and 8 h fault soaks (`./scripts/fault-soak.sh 14400 2 vt`, `28800`) and an x264 soak. Thread and Address Sanitizer passed the CI unit and media sets on 2026-12-16; add them to CI if runner time allows.
10. Report `phys_footprint` beside RSS in `EnduranceTests`, and keep one connection up for a whole endurance run.
