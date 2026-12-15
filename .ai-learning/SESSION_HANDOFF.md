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

## 3.1.1 local release package (2026-12-15, Claude)
- Version set to 3.1.1, build 30 in `Resources/Info.plist`; CHANGELOG "Unreleased" became "## 3.1.1"; README gained a "First launch" section.
- Default suite: 210 executed, 12 skipped, 0 failed, 0 Swift warnings.
- Built with `STREAMSHADOWS_DIST_DIR` in a scratch folder (repo `dist/` untouched), signed "Apple Development: Created via API (3RCC44MNJ5)", team MJ53Q33F9P, not notarized (`spctl` rejects). Artifacts: `/Volumes/NVME1TB/AI-Workspace/output/releases/StreamShadows/3.1.1/`.
- Not pushed, tagged or published. No release audit doc (`docs/RELEASE-3.1.1-AUDIT.md`) was written.
