# Agent guide for StreamShadows

Read `.ai-learning/` first: `SESSION_HANDOFF.md` for the latest state, `KNOWN_ISSUES.md` and `IMPROVEMENT_BACKLOG.md` for open work, `ARCHITECTURE.md` for the media pipeline. Human-facing build and release details live in `docs/DEVELOPMENT.md` and `docs/QA.md`.

## Product review

Use the 100-point [ShadowCode standard](.ai-learning/PRODUCT_EXCELLENCE.md). Add measured workflow evidence, limitations and lessons to that record. Feature count earns no points.

## Build and test

```bash
swift test -c release                      # default suite, about 4 minutes, needs ffmpeg + ffprobe
swift test -c release --filter Studio3Tests # one class
./scripts/build-app.sh debug               # app bundle in dist/
```

Pass `--scratch-path <dir>` to keep build output outside the repo. Opt-in suites use `STREAMSHADOWS_*` environment variables (see `.ai-learning/PROJECT_PROFILE.md`). Run media tests alone; they launch many FFmpeg processes.

## Rules

- Check `git status` before editing and before committing. Other agents work in this repo; do not overwrite changes you did not make.
- `dist/` may hold the owner's working app. Do not overwrite it unless asked (`STREAMSHADOWS_DIST_DIR` stages elsewhere).
- Do not push, tag, publish releases, change version numbers or edit `.github/workflows/` without the owner's go-ahead.
- Stream keys, server addresses with credentials and browser-layer URLs belong in Keychain. Never log them, put them in preferences, or pass them to FFmpeg's arguments. Keep test fixtures synthetic.
- Add a regression test for each fix. Keep `.ai-learning/` factual and update `SESSION_HANDOFF.md` and `TEST_HISTORY.md` at the end of a session.
