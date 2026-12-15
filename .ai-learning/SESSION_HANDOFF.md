# Session handoff

**Last session:** 2026-12-15, Claude (one controlled improvement cycle on 3.1.0). Nothing was pushed, tagged or released. `dist/` was not touched.

## Done
- 2e338df: fixed a test that failed on a clean checkout because Foundation returned symlink-resolved temp paths (see TEST_HISTORY.md).
- 34dc5e6: `ReplayBuffer.Clip.save` (`Sources/StreamShadows/Services/ReplayBuffer.swift`) now deletes its `.streamshadows-<UUID>.mp4` staging file when FFmpeg fails, is killed or stops reading. Before this, the Library listed the fragment as an unrecoverable interrupted recording and the next launch announced it. A complete file that fails to move into place is still kept. Regression test: `testFailedReplaySaveRemovesItsStagingFile`.
- Added `.ai-learning/`, `AGENTS.md`, `CLAUDE.md` and an Unreleased CHANGELOG entry.

## State
- Default suite: 209 executed, 12 skipped, 0 failed, 0 Swift warnings.
- Version numbers are unchanged (3.1.0, build 29).

## Next
Start with `KNOWN_ISSUES.md` #1 (server addresses with a key in the path stored in plain preferences; needs an owner decision) and #2 (quit can wait without a bound on the recorder).
