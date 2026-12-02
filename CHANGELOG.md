# Changelog

## 1.5.0

Build 11 for Apple silicon, macOS 14 or later.

- The studio groups recording and live controls around the preview, shows the active capture format, and gives mixer levels, destination status and inspector controls descriptive accessibility labels.
- Reselect a stalled source to restart capture. Window recovery retains the intended game after a temporary discovery gap, and late device callbacks are tied to the original session.
- A Quartz rendering path preserves preview and recording composition when Metal is unavailable. Audio resampling now carries sample timing across microphone and system-audio buffers of different lengths.
- Multi-destination broadcasts with auto-reconnect enabled retry a temporarily unavailable destination while healthy feeds continue. Encoder diagnostics preserve specific failure reasons and redact stream keys.
- Twitch uses encrypted RTMPS for new setups and when resetting the server preset. Upgrades retain explicit server addresses.
- Release packaging checks the bundle version, architecture and signature, verifies the extracted ZIP and writes a SHA-256 checksum. A macOS CI workflow exercises software encoding, recording and package verification.

## 1.4.0

- Improved display and window discovery, added searchable window cards and preview controls, and introduced keyboard shortcuts for switching and refreshing capture targets.
