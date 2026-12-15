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

Use a trusted FFmpeg build. StreamShadows connects to the server and supplies your stream key. FFmpeg sees a temporary loopback address and placeholder values for the key, server path and query. Prefer RTMPS to encrypt the connection. Avoid usernames and passwords in custom server addresses because FFmpeg still receives those login fields in its command line.

The downloadable build uses an Apple Development signature and has no Apple notarization ticket. Gatekeeper may block it on first launch. The source build instructions below are also available.

## Studio 3.0

Click the sliders beside the app name or open **Studio** in the menu bar. The [3.0.0 verification report](docs/RELEASE-3.0.0-AUDIT.md) covers local streaming, recording, recovery and update tests.

| Tool | What you can do |
| --- | --- |
| [Preflight](docs/images/studio-preflight.png) | Review capture, audio, server settings and total upload rate. **Test Encoder** runs a short local H.264/AAC encode using synthetic picture and sound. It never publishes or authenticates with a platform. |
| [Scenes](docs/images/studio-scenes.png) | Save a layout, create a muted title slate, rename a scene or add text, image and HTTPS browser layers. Move and size each layer independently. **Save Layout** keeps edits for the next scene switch. |
| [Profiles](docs/images/studio-profiles.png) | Save and recall output settings, enabled platforms, mixer levels and a scene selection while idle. Profiles reuse the current server and key for each service. |
| [Recording](docs/images/studio-recording.png) | Set a low-storage warning, schedule a take or start a 30, 60, 90 or 120 second replay buffer. |
| Library | Preview, rename, open or reveal recordings and recover interrupted takes in the selected recording folder. |
| [Performance](docs/images/studio-performance.png) | Check missed frame slots, render time, encoder drops and uplink history. Performance mode limits preview to 12 fps and 640 pixels on the long side. |
| [Shortcuts](docs/images/studio-shortcuts.png) | Enable system-wide shortcuts for recording, pause, replay, live, microphone and scenes. These work while another app is in front. |
| Updates | Check for a new release or opt in to updating on quit. Automatic updates check GitHub at launch and verify the archive hash, bundle ID, version and Apple signing team. The previous bundle is kept as a hidden backup. |

[**Vertical output**](docs/images/studio-portrait.png) is available at 720×1280 (30 fps) and 1080×1920 (30 or 60 fps). Select a vertical preset in Output. Choose **Crop screen to fill canvas** for a center crop or leave it off to fit the entire screen. All destinations and recordings share this canvas.

**Browser layers** show a 960×540 visual snapshot up to eight times per second. Use trusted HTTPS widgets that work without login, clicks, audio or camera access. StreamShadows keeps widget addresses in Keychain. Image layers refer to the selected file, so keep it in place.

**Instant replay** uses an additional encoder and up to 200 MiB of encoded media in memory. The preview header shows the buffered duration. Click it or press ⌘⇧S to save the most recent clip as MP4. The beginning aligns to a keyframe. If you just started buffering, you get only the available footage. Unsaved footage is discarded when you stop the buffer or quit.

**Recording protection** watches free space on the recording volume. The time remaining is an estimate based on average file growth. If free space falls to the greater of 150 MiB or five seconds of estimated writes, the app stops recording while the stream continues. Disk errors and sudden disconnects can still interrupt a take. If saving stalls for 15 seconds, a **Force Stop** option appears. Use it only for a stuck encoder, since it can leave an incomplete take. After an interruption, reopen the app or select the original folder in Output. Choose **Library → Recover Copy** to remux usable fragments and check the first video frame. The original stays in place. An empty file or a file without complete video packets may be unrecoverable.

**Scheduled recording** uses the current sources, format and default folder at the scheduled start. Leave the Mac powered on with the app running. Closing the main window leaves an armed schedule in the menu bar. A one-time schedule skips the save dialog and countdown. It will never stop an unrelated manual take.

**Audio** offers a headphone monitor for the processed microphone or outgoing mix. To edit audio later, turn on **Add desktop and microphone tracks** in Output. A change to the audio output device stops monitoring. Check your headphones before turning it back on. The default stereo track is the mix. Two additional stereo tracks preserve the separate sources, including faders and mutes. Microphone, desktop and master mute settings survive a restart. Headphone monitoring starts off. Selecting a scene applies its saved microphone and desktop mutes.

During a multistream broadcast, the [NO OUTPUT indicator](docs/images/studio-no-output.png) appears after the last connection has stopped or failed. Open **Destinations** and retry a service while local recording continues.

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
  - **Hardware send queue.** Every encoded packet carries its capture time. If the connection falls behind, StreamShadows skips anything older than the latency budget (500 ms in Ultra-Low, 1.2 s in Balanced), resumes on a fresh keyframe and lowers the video bitrate. When the connection recovers, the bitrate climbs back to your preset. Single-destination hardware streams account for queued TCP bytes. In multistream, one encoder feeds separate copy-only FFmpeg workers. A slow receiver can shed packets independently. Send delay measures the local handoff. Platform ingest and player buffering add further delay. The software x264 publisher sends timestamped audio and video together, so pauses and low-frame-rate sources retain their timing without padding video with duplicate frames. Late receivers can resume at the next elapsed-time keyframe.
  - Native destination cards for **YouTube**, **Twitch**, **X (Twitter)**, **Kick**, **Facebook Live**, **Instagram Live**, **TikTok LIVE**, **LinkedIn Live**, **Rumble**, **Steam Broadcasting**, **Vimeo**, **Restream**, **SOOP**, **CHZZK**, **Bilibili Live**, **Picarto**, and **Custom RTMP(S)** — organized under a categorized **+ Add** menu with verified RTMPS/RTMP defaults, inline URL validation, direct dashboard links, automatic per-service encoder limit caps (`PublishingProfile`), and simultaneous multi-streaming (one shared encode with independent output workers).
  - **Auto-reconnect with exponential backoff** (up to 5 attempts) on transient network drops, live **Stream Health**, **32-sample Bitrate Sparkline**, **Send delay** and **Uplink limited** readouts, plus **macOS Keychain** stream key storage with log redaction and automatic key masking during streams and recordings.
- **Native macOS Studio Ergonomics**:
  - **Focus Preview (`⌘⇧F`)**: Collapse the inspector sidebar with one click or shortcut for a distraction-free monitor during gameplay.
  - **Scene Presets** (`⌘1`–`⌘9`) let you switch between your saved layouts, including **Gameplay**, **Game + Cam**, **Just Chatting**, **Starting Soon** and **Be Right Back**.
  - **Menu bar controls** show the broadcast, recording, replay or scheduled state. From the menu bar, you can pause a take, save a replay or cancel a schedule.
  - **Quit confirmation & graceful flush**: warns before quitting during an active stream/recording and waits for asynchronous finalization before exit. Force Stop can leave a partial take.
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

When X is enabled, the shared live feed uses up to 1080p30 (or 720p60) and 128 kbps AAC. A simultaneous recording keeps the selected resolution and frame rate. With **Auto-reconnect** enabled before going live, the encoder retries a dropped multistream destination up to three times while the other feeds and local recording continue. If retries fail, open [Destinations](docs/images/studio-disconnected.png) and click **Retry Destination**. You can also stop a single route or cancel its retry. The shared encoder stays running until you stop the broadcast. If the whole encoder exits unexpectedly, the app can restart it up to five times with increasing delays.

### If viewers see a growing delay

**Connection** opens **Output → Live connection**. **Send pace** shows seconds of video passed to FFmpeg per second of elapsed time. A reading near 1.00× means real time. **Send delay** includes the time spent waiting for the local handoff. YouTube measures arrivals farther downstream, so its stream health can differ from these local readings.

For a single hardware destination, **TCP queue** estimates how much stream time is waiting for transmission or acknowledgment. **Queue jitter** measures variation in that estimate. Each bar shows the highest queue reading in one second. After stopping, **Last stream** keeps the chart and session peaks until the next manual start or app exit. A dash means a measurement is unavailable.

If YouTube reports that data is arriving faster than real time, choose **Connection → Copy report** while the warning is visible. The down and up arrows count observed reductions and increases in the video target. The report includes the lowest target and how many sampled seconds reached 150 ms of queued data. It copies numeric readings to the clipboard and excludes stream keys, addresses and logs. After stopping, use **Output → Last stream → Copy report**.

Check for **Uplink limited**, **Queue spike**, or **Sending fast**. The encoder can reduce bitrate while keeping the selected resolution. On shared Wi-Fi, pause background uploads and compare the graph with YouTube’s warning time. **Output → Stream logs** records bitrate changes. See the [2.7.1 Wi-Fi test results](docs/RELEASE-2.7.1-AUDIT.md) for the limits of local measurements.

For a game stream, 720p30 with the Apple hardware encoder is a tested starting point. The **Sending** indicator confirms encoder activity. Check the platform preview for the picture your audience receives. The local latency test measured the time from a generated frame to a decoded frame on the same Mac. Internet delivery and viewer buffering add further delay.

Run the local media checks with `STREAMSHADOWS_STRESS=1 swift test -c release`. Maintainers can build and verify the signed ZIP with `./scripts/verify-release-local.sh --extended`. The integration suite needs FFmpeg and ffprobe and uses loopback receivers and synthetic footage. `./scripts/measure-uplink-latency.sh` measures latency through a modeled congested uplink, and the [2.3.0 release audit](docs/RELEASE-2.3.0-AUDIT.md) explains how.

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
| `⌘1`–`⌘9` | Switch between saved scene presets |
| `⌘⇧S` | Save instant replay |

Global shortcuts use ⌘⌥⇧ with R, P, S, M, L or 1–9. Enable them under Studio → Shortcuts. The live shortcut takes effect immediately.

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

To test both H.264 encoders and AAC without opening the studio, use the command below. It uses automatically detected FFmpeg and a synthetic 720p30 picture. No camera, microphone or destination is needed.

```bash
dist/StreamShadows.app/Contents/MacOS/StreamShadows --check-encoder
```

Run the test suite with Swift Package Manager.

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

For build options, architecture, regression tests, signing and packaging, see the [developer guide](docs/DEVELOPMENT.md). Changes by release are in the [changelog](CHANGELOG.md). See the [3.0.0 release audit](docs/RELEASE-3.0.0-AUDIT.md) for test results and limitations. The [QA report](docs/QA.md) indexes earlier measurements.
