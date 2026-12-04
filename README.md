# StreamShadows

A native macOS livestreaming and recording studio built with SwiftUI, ScreenCaptureKit, AVFoundation, Metal-backed CoreImage, and hardware-accelerated H.264/AAC encoding.

Stream your desktop, a single application window, your camera, or both (with rounded or circular Picture-in-Picture) to **YouTube**, **Twitch**, **X (Twitter)**, and **Custom RTMP(S)** (Kick, Rumble, Restream, etc.) — individually or simultaneously — up to **1440p60**, and record locally to **MP4**, **MKV**, or **MOV**.

![StreamShadows in dark mode showing the live encoder slowdown, studio preview, mixer and Sources inspector with sample content](docs/images/studio-dark.png)

[Compact preflight and YouTube setup](docs/images/studio-light.png) · [Output and local latency check](docs/images/studio-output.png)

The screenshots render the native studio with sample footage and telemetry.

## Download for Mac

[Download the latest Apple silicon release](https://github.com/ShadowfetchStudio/streamshadows/releases/latest). Choose the ZIP ending in `-mac-arm64.zip`. The release notes identify the build, signature and SHA-256 digest.

1. On an Apple silicon Mac running macOS 14 or later, quit StreamShadows, expand the ZIP, and drag **StreamShadows.app** into **Applications**. Choose **Replace** when updating an existing installation.
2. Install FFmpeg separately. If you use Homebrew, run `brew install ffmpeg`. In StreamShadows, open **Output → FFmpeg Engine** to check the detected executable or enter its path.
3. Open StreamShadows and grant the capture permissions for the sources you plan to use. After enabling screen recording in System Settings, quit and reopen the app.

Use a trusted FFmpeg executable. During a broadcast, local tools able to inspect its process arguments can read the destination stream keys.

The downloadable build uses an Apple Development signature and has no Apple notarization ticket. Gatekeeper may block it on first launch. The source build instructions below are also available.

On an M6 Mac mini, three paired 720p30 tests measured how quickly a picture change reached a local decoder while the encoder input was throttled. VideoToolbox latency fell from **574 to 261 ms (54.5%)** and software H.264 fell from **534 to 197 ms (63.1%)**. In the unthrottled controls, VideoToolbox measured 191 ms in 2.0 and 225 ms in 2.1, while software H.264 measured 87 and 92 ms. [Measurements and workload](docs/QA.md) · [YouTube setup and troubleshooting](docs/YOUTUBE.md)

## Capturing a game

In **Sources → Single Window**, filter by game or window title, then choose the window by name and dimensions. The picker includes windows on other Spaces. StreamShadows keeps the same window selected through title changes and resizing. After a Space change it refreshes the list and reconnects a replacement window when the running application and title identify exactly one candidate. If several match, select the intended window in the preview bar or Sources.

For exclusive fullscreen games that macOS exposes only as a display, choose **Full Screen** and select the monitor showing the game. Confirm the game appears in the preview before recording or going live. The refresh button in Sources updates screens and windows independently of camera and microphone discovery. If a source stalls, reselect the same display, window or camera to retry it.

## Features

- **Full-Screen & Single-Window Capture (`ScreenCaptureKit` + `NSScreen`)**:
  - Lists every connected display immediately by its macOS monitor name and resolution, with clickable screen cards in **Sources** and a quick switcher in the preview bar.
  - Switch between **Full Screen** and **Single Window** capture (`SCContentFilter(desktopIndependentWindow:)`).
  - **Hide StreamShadows from capture** toggle (enabled by default) prevents the infinite "hall of mirrors" preview loop when capturing the display StreamShadows is on.
- **1080p Camera & Picture-in-Picture (`AVFoundation` + Metal `CoreImage`)**:
  - Switch seamlessly between **Screen Only**, **Camera Only**, and **Screen + Cam** (Picture-in-Picture) with configurable corner placement, size, **Rounded / Circle / Sharp** shape masks, and horizontal mirror toggle.
  - Prefers **1080p** camera capture (with automatic 720p fallback), reusable ref-counted `FrameBufferPool`, wall-clock pacing, and automatic **idle GPU pause** when minimized/hidden.
- **Real-Time Audio Mixer & Mic FX**:
  - Independent **Desktop Sound**, **Microphone**, and **Master Output** sliders, mute buttons, enable toggles, and live peak VU meters (with clear indicator when Desktop Sound is unavailable in Camera Only mode).
  - Built-in **Mic FX** popover with adjustable **Noise Gate** (silences keyboard/fan noise) and **Mic Sync Delay (0–300 ms)** for lip-syncing USB mics with webcams.
  - Supports built-in mics and 16/24/32-bit USB/XLR interfaces (48 kHz stereo conversion, O(1) `FloatRingBuffer`, soft-clipping limiter, wall-clock drift protection, and USB hot-plug detection).
- **Local Recording (MP4, MKV, MOV)**:
  - Clicking **Record** prompts with a native macOS **Save dialog** so you can choose the exact folder and filename for each recording (configurable in the **Output** tab to either ask every time or save directly to your default folder).
  - Supports **standalone recording** or **simultaneous recording while live**, **Pause / Resume**, optional **3-second countdown**, live **file-size readout**, pre-flight **disk-space checks**, fragmented MP4/MOV (`+frag_keyframe+empty_moov+default_base_moof`), and graceful FIFO EOF finalization.
- **Multi-Platform Streaming (YouTube, Twitch, X)**:
  - Built-in presets for **YouTube**, **Twitch**, and **X (Twitter)** with editable `rtmp://` / `rtmps://` ingest URLs, inline validation, and simultaneous multi-streaming (`tee` muxer with target escaping).
  - **Auto-reconnect with exponential backoff** (up to 5 attempts) on transient network drops, real `ffmpeg` error extraction, bounded video buffering, encoder progress and per-destination disconnect warnings, and **macOS Keychain** stream key storage with log redaction.
- **Native macOS Studio Ergonomics**:
  - **Menu Bar Extra** with live `SENDING` / `REC` / `PAUSED` status and quick Show, Record, Pause, Go Live, and Mute Mic controls.
  - **Quit confirmation & graceful flush**: warns before quitting during an active stream/recording and synchronously finalizes the recording file before exit.
  - Automatic macOS display sleep prevention (`IOPMAssertion`) while live or recording.

## Record a high-quality video on Mac

1. In **Sources**, choose the screen, window or camera you want to record. Check the preview and enable the audio sources you want in the mixer.
2. In **Output**, choose a resolution and frame rate. **1080p30** works well for desktop tutorials. Choose **1080p60** for fast game footage. Under **Local Recording**, turn on **High-quality recording**. The app remembers your choice.
3. Click **Record** (⌘⇧R), choose where to save the file, then record. Use ⌘⇧P to pause or resume. Click **Stop Rec** when finished. **Output → Local Recording → Reveal Last** opens the saved file in Finder.

Recording works offline without a destination or stream key. You can also start a high-quality recording during a broadcast. The local file keeps the selected capture resolution and frame rate, including when X limits the live feed. The additional bitrate goes only to the local file. You can change recording quality before the next take.

With the Apple hardware encoder, high quality targets 12 Mbps at 720p30, 20 Mbps at 720p60, 24 Mbps at 1080p30 and 40 Mbps at 1080p60. Budget roughly **11 GB per hour at 1080p30** or **18 GB per hour at 1080p60**, including stereo audio. Actual size varies with the footage. With software x264, high quality uses CRF 16 and standard uses CRF 20. High quality also raises the AAC audio target from 192 to 320 kbps. MP4, MOV and MKV all support both settings. Standard is the default for new installations and upgrades.

## Starting a broadcast

1. Choose a source and check the picture and audio meters in the preview.
2. In **Destinations**, enable the platforms you want. Paste the stream key for each one. For X, also paste the regional server address supplied by X Producer. **Set Up Stream** takes you to the missing setting.
3. The preflight strip opens the relevant inspector for each source, destination or output issue. Press **Go Live**. **Sending** means the encoder is sending frames. Confirm the preview and start the broadcast in the platform dashboard if automatic start is off.
4. For an interactive YouTube stream, select low or ultra-low latency in YouTube Live Control Room before going live. The app controls capture and encoder buffering. The platform controls viewer playback delay.

When X is enabled, the shared live feed uses up to 1080p30 (or 720p60) and 128 kbps AAC. A simultaneous recording keeps the selected resolution and frame rate. With **Auto-reconnect** enabled before going live, the encoder retries a dropped multistream destination up to three times while the other feeds and local recording continue. If those retries fail, the header marks the disconnected destination. If the whole encoder exits unexpectedly, the app can restart it up to five times with increasing delays.

For a game stream, 720p30 with the Apple hardware encoder is a tested starting point. The **Sending** indicator confirms encoder activity. Check the platform preview for the picture your audience receives. The local latency test measured the time from a generated frame to a decoded frame on the same Mac. Internet delivery and viewer buffering add further delay.

Run the local release checks with `STREAMSHADOWS_STRESS=1 swift test -c release`. The integration suite needs FFmpeg and ffprobe and uses loopback receivers and synthetic footage.

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌥⌘P` | Toggle Focus Preview |
| `⌘⇧R` | Start / Stop Recording |
| `⌘⇧P` | Pause / Resume Recording |
| `⌘⇧L` | Go Live / Stop Stream |
| `⌘⇧M` | Mute / Unmute Microphone |
| `⌘⇧T` | Switch between full-screen and single-window capture |
| `⌘⇧D` | Cycle connected displays |
| `⌘⇧U` | Refresh displays and windows |

## Requirements

- macOS 14.0 (Sonoma) or later
- Xcode 27.1 with Swift 6.4 to reproduce the release build
- `ffmpeg` installed on your Mac (auto-detected from app bundle, `~/.local/bin/ffmpeg`, `/opt/homebrew/bin/ffmpeg`, `/usr/local/bin/ffmpeg`, `PATH`, or configurable in **Output**)

## Build, Install & Run

Build the native app bundle. The script selects an Apple Development identity when available.

```bash
./scripts/build-app.sh release
```

To copy your current FFmpeg executable into `Contents/Resources/ffmpeg`, use the following build option. Any dynamic libraries that executable needs must also be available on the target Mac.

```bash
./scripts/build-app.sh release --bundle-ffmpeg
```

Reveal the built app in Finder, quit any running copy, and drag the new app into **Applications**.

```bash
open -R dist/StreamShadows.app
```

Run unit tests:

```bash
swift test
```

## macOS Permissions

macOS requests permission for each capture source you use.

1. **Screen & System Audio Recording** — click **Grant Screen Recording Access** (opens System Settings → Privacy & Security → Screen & System Audio Recording), toggle **StreamShadows** ON, then quit and reopen the app once so macOS activates the grant.
2. **Camera** — prompted once if you use **Camera Only** or **Screen + Cam** mode.
3. **Microphone** — prompted once when microphone capture is enabled.

## Platform Setup Tips

- **YouTube**: YouTube Studio → Go Live → copy your Stream Key. Default server: `rtmps://a.rtmps.youtube.com/live2/`
- **Twitch**: Twitch Creator Dashboard → Settings → Stream → copy your Primary Stream Key. New setups use the encrypted ingest server `rtmps://ingest.global-contribute.live-video.net:443/app/`. Existing installations keep the saved server. Use **Destinations → Twitch → Reset** to select the current preset. To check the connection while your channel stays offline, follow [Twitch Inspector’s bandwidth-test instructions](https://inspector.twitch.tv/). Restore your regular key before a public broadcast.
- **X (Twitter)**: X Media Studio → Producer → Sources → create an RTMP source and paste both the assigned RTMP/RTMPS Server URL and Stream Key.

## Developer and release guide

For build options, architecture, regression tests, signing and packaging, see the [developer guide](docs/DEVELOPMENT.md). Changes by release are in the [changelog](CHANGELOG.md). For the installed build and GitHub checks, see the [2.1.0 release audit](docs/RELEASE-2.1.0-AUDIT.md). The [media QA report](docs/QA.md) includes latency trials and historical endurance measurements.
