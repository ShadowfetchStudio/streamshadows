# Failed approaches

- **Separate build then `swift test --skip-build`** (`swift build -c release --build-tests --scratch-path X` then `swift test -c release --skip-build --scratch-path X`): the test target could not resolve the `StreamShadows` module in release, so no test bundle was produced. Use `swift test -c release --scratch-path X` in one step.
- **Setting `STREAMSHADOWS_TEST_DIRECTORY=/private/tmp/...` to avoid the /var symlink** did not help: `TestStorage.root` applies `standardizedFileURL`, which turns `/private/tmp/...` back into `/tmp/...`, a symlink again. Fixing the comparison in the test was the right fix.
