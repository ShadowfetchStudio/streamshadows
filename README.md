# StreamShadows

A native macOS livestreaming and recording studio built with SwiftUI, ScreenCaptureKit, AVFoundation, Metal-backed CoreImage, and hardware-accelerated H.264/AAC encoding.

Stream your desktop, a single application window, your camera, or both (with rounded or circular Picture-in-Picture) to **17 native streaming destinations** — **YouTube**, **Twitch**, **X (Twitter)**, **Kick**, **Facebook Live**, **Instagram Live**, **TikTok LIVE**, **LinkedIn Live**, **Rumble**, **Steam Broadcasting**, **Vimeo**, **Restream**, **SOOP**, **CHZZK**, **Bilibili Live**, **Picarto**, and **Custom RTMP(S)** — individually or simultaneously up to **1440p60**, and record locally to **MP4**, **MKV**, or **MOV**.

![StreamShadows in dark mode showing the studio preview, live Ultra-Low latency telemetry, mixer, and Sources inspector](docs/images/studio-dark.png)

[View the Output & Stream Latency controls](docs/images/studio-output.png) · [View the compact studio in light mode](docs/images/studio-light.png)

## Download for Mac

> **Platform Support:** StreamShadows is built and maintained exclusively for **macOS on Apple silicon (macOS 14+)**. Linux and Windows versions are not supported and will not be updated going forward.

[Download the latest Apple silicon release](https://github.com/ShadowfetchStudio/streamshadows/releases/latest). Choose the ZIP ending in `-mac-arm64.zip`. The release notes identify the build, signature and SHA-256 digest.

1. On an Apple silicon Mac running macOS 14 or later, quit StreamShadows, expand the ZIP, and drag **StreamShadows.app** into **Applications**. Choose **Replace** when updating an existing installation.
2. Install FFmpeg separately. If you use Homebrew, run `brew install ffmpeg`. In StreamShadows, open **Output → FFmpeg Engine** to check the detected executable or enter its path.
3. Open StreamShadows and grant the capture permissions for the sources you plan to use. After enabling screen recording in System Settings, quit and reopen the app.

Use a trusted FFmpeg executable. During a broadcast, local tools able to inspect its process arguments can read the destination stream keys.

The downloadable build uses an Apple Development signature and has no Apple notarization ticket. Gatekeeper may block it on first launch. The source build instructions below are also available.

## Studio 2.8

StreamShadows 2.8 brings an Apple Pro Studio visual language with neutral color-accurate charcoal Dark Mode and crisp Light Mode, an in-app **Output → Appearance** (`System` / `Light` / `Dark`) switcher, Apple System Blue controls, and broadcast-standard green/amber/red audio peak meters — while preserving the 2.7 hardware Wi-Fi pacing, broadcast strip, and Keychain security architecture.

The broadcast strip shows send delay and output health while streaming. Open a destination from the studio to check its configuration, including in Focus Preview. Camera-only capture now renders arriving frames between timer ticks. Mixer and scene controls persist individual changes as you work.

Addresses containing login information, queries or fragments are stored in macOS Keychain alongside the separately stored stream keys. Existing addresses migrate on launch after a successful Keychain write. If macOS reports that Keychain is locked, unlock it and reopen the app.

Single-destination hardware streams pace audio and video together through Wi-Fi slowdowns. When congestion keeps returning, the encoder can hold the bitrate below the rate that caused trouble for up to 90 seconds before trying a smaller increase. This can soften fine detail for longer after Wi-Fi recovers.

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
- **Apple Silicon Ultra-Low Latency Streaming (17 Native Destinations)**:
  - Native in-process **`VideoToolboxEncoder` (`VTCompressionSession`)** with zero-probe single-pipe Matroska remuxing (`-c:v copy`), phase-locked `FrameCompositor` dispatch, `-tcp_nodelay 1`, and selectable **Ultra-Low (1s keyframes)** / **Balanced (2s keyframes)** latency modes in **Output**.
  - **Hardware send queue.** Every encoded packet carries its capture time. If the connection falls behind, StreamShadows skips anything older than the latency budget (500 ms in Ultra-Low, 1.2 s in Balanced), resumes on a fresh keyframe and lowers the video bitrate. When the connection recovers, the bitrate climbs back to your preset. Single-destination hardware streams account for queued TCP bytes. In multistream, each FFmpeg output has its own queue so a slow receiver can shed packets independently. Send delay measures the local handoff. Platform ingest and player buffering add further delay. The software x264 publisher sends timestamped audio and video together, so pauses and low-frame-rate sources retain their timing without padding video with duplicate frames. Late receivers can resume at the next elapsed-time keyframe.
  - Native destination cards for **YouTube**, **Twitch**, **X (Twitter)**, **Kick**, **Facebook Live**, **Instagram Live**, **TikTok LIVE**, **LinkedIn Live**, **Rumble**, **Steam Broadcasting**, **Vimeo**, **Restream**, **SOOP**, **CHZZK**, **Bilibili Live**, **Picarto**, and **Custom RTMP(S)** — organized under a categorized **+ Add** menu with verified RTMPS/RTMP defaults, inline URL validation, direct dashboard links, automatic per-service encoder limit caps (`PublishingProfile`), and simultaneous multi-streaming (`tee` muxer with target escaping).
  - **Auto-reconnect with exponential backoff** (up to 5 attempts) on transient network drops, live **Stream Health**, **32-sample Bitrate Sparkline**, **Send delay** and **Uplink limited** readouts, plus **macOS Keychain** stream key storage with log redaction and automatic key masking during streams and recordings.
- **Native macOS Studio Ergonomics**:
  - **Focus Preview (`⌘⇧F`)**: Collapse the inspector sidebar with one click or shortcut for a distraction-free monitor during gameplay.
  - **Scene Presets (`⌘1`–`⌘3`)**: Switch between **Gameplay**, **Game + Cam**, and **Just Chatting** layouts instantly and save custom layouts back into any scene.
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
2. In **Destinations**, click **+ Add** to add any of the 17 supported services, then enable the platforms you want and paste each stream key. For services that assign per-account or per-session servers (such as X, Instagram Live, TikTok LIVE, LinkedIn Live, and Rumble), paste the assigned RTMP/RTMPS server URL as well. **Set Up Stream** takes you to any missing setting.
3. Press **Go Live**. **Sending** means the encoder is sending frames. Confirm the preview and start the broadcast in the platform dashboard if automatic start is off.
4. For an interactive YouTube stream, select low or ultra-low latency in YouTube Live Control Room before going live. The app controls capture and encoder buffering. The platform controls viewer playback delay.

When X is enabled, the shared live feed uses up to 1080p30 (or 720p60) and 128 kbps AAC. A simultaneous recording keeps the selected resolution and frame rate. With **Auto-reconnect** enabled before going live, the encoder retries a dropped multistream destination up to three times while the other feeds and local recording continue. If those retries fail, the header marks the disconnected destination. If the whole encoder exits unexpectedly, the app can restart it up to five times with increasing delays.

### If viewers see a growing delay

**Connection** opens **Output → Live connection**. **Send pace** shows seconds of video passed to FFmpeg per second of elapsed time. A reading near 1.00× means real time. **Send delay** includes the time spent waiting for the local handoff. YouTube measures arrivals farther downstream, so its stream health can differ from these local readings.

For a single hardware destination, **TCP queue** estimates how much stream time is waiting for transmission or acknowledgment. **Queue jitter** measures variation in that estimate. Each bar shows the highest queue reading in one second. After stopping, **Last stream** keeps the chart and session peaks until the next manual start or app exit. A dash means a measurement is unavailable.

If YouTube reports that data is arriving faster than real time, choose **Connection → Copy report** while the warning is visible. The down and up arrows count observed reductions and increases in the video target. The report includes the lowest target and how many sampled seconds reached 150 ms of queued data. It copies numeric readings to the clipboard and excludes stream keys, addresses and logs. After stopping, use **Output → Last stream → Copy report**.

Check for **Uplink limited**, **Queue spike**, or **Sending fast**. The encoder can reduce bitrate while keeping the selected resolution. On shared Wi-Fi, pause background uploads and compare the graph with YouTube’s warning time. **Output → Stream logs** records bitrate changes. See the [2.7.1 Wi-Fi test results](docs/RELEASE-2.7.1-AUDIT.md) for the limits of local measurements.

For a game stream, 720p30 with the Apple hardware encoder is a tested starting point. The **Sending** indicator confirms encoder activity. Check the platform preview for the picture your audience receives. The local latency test measured the time from a generated frame to a decoded frame on the same Mac. Internet delivery and viewer buffering add further delay.

Run the local release checks with `STREAMSHADOWS_STRESS=1 swift test -c release`. The integration suite needs FFmpeg and ffprobe and uses loopback receivers and synthetic footage. `./scripts/measure-uplink-latency.sh` measures latency through a modeled congested uplink, and the [2.3.0 release audit](docs/RELEASE-2.3.0-AUDIT.md) explains how.

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘⇧R` | Start / Stop Recording |
| `⌘⇧P` | Pause / Resume Recording |
| `⌘⇧L` | Go Live / Stop Stream |
| `⌘⇧M` | Mute / Unmute Microphone |
| `⌘⇧T` | Switch between full-screen and single-window capture |
| `⌘⇧D` | Cycle connected displays |
| `⌘⇧U` | Refresh displays and windows |
| `⌘⇧F` | Toggle Focus Preview (hide / show inspector sidebar) |
| `⌘1`–`⌘3` | Switch between saved Scene Presets |

## Requirements

- macOS 14.0 (Sonoma) or later
- Xcode 27.1 with Swift 6.4 to reproduce the release build
- `ffmpeg` with the `setts` filter for hardware streaming (auto-detected from app bundle, `~/.local/bin/ffmpeg`, `/opt/homebrew/bin/ffmpeg`, `/usr/local/bin/ffmpeg`, `PATH`, or configurable in **Output**)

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

For build options, architecture, regression tests, signing and packaging, see the [developer guide](docs/DEVELOPMENT.md). Changes by release are in the [changelog](CHANGELOG.md). The [2.6.1 audit](docs/RELEASE-2.6.1-AUDIT.md) covers the recorder timing correction. The [2.6.0 audit](docs/RELEASE-2.6.0-AUDIT.md) records the studio redesign, live latency measurements and 59-session endurance run. The [QA report](docs/QA.md) indexes earlier measurements and coverage limits.
