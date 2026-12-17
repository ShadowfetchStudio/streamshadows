# StreamShadows

**Source candidate · 3.6.1 build 46** · [Crucible review](.ai-learning/CRUCIBLE_2026-12-17_R12.md). Existing downloads are unchanged. A muted slate no longer starts the microphone session. Unmuting still enables narration when the microphone is enabled and authorized.

StreamShadows is a native macOS studio for recording and livestreaming on Apple silicon. Share a display, a single window, a camera, or a layered scene. Send one live feed to up to 17 destinations and keep a local MP4, MKV, or MOV recording.

[**Download for Mac**](https://github.com/ShadowfetchStudio/streamshadows/releases/latest) · [What's new in 3.6](#whats-new-in-36) · [First broadcast](#starting-a-broadcast) · [Keyboard shortcuts](#keyboard-shortcuts)

![StreamShadows with a live preview, connection readings, scenes and the audio mixer in dark mode](docs/images/studio-dark.png)

[Light mode](docs/images/studio-light.png) · [Compact layout](docs/images/studio-compact.png) · [Focus with guides](docs/images/studio-focus.png) · [Camera overlay](docs/images/studio-camera.png) · [Vertical video](docs/images/studio-portrait.png)

## Download for Mac

**Requires macOS 14 or later, Apple silicon, and a separate installation of FFmpeg.**

[Download the latest Apple silicon release](https://github.com/ShadowfetchStudio/streamshadows/releases/latest). Choose the ZIP ending in `-mac-arm64.zip`. The release notes identify the build, signature and SHA-256 digest.

1. On an Apple silicon Mac running macOS 14 or later, quit StreamShadows, expand the ZIP, and drag **StreamShadows.app** into **Applications**. Choose **Replace** when updating an existing installation.
2. Install FFmpeg separately. If you use Homebrew, run `brew install ffmpeg`. In StreamShadows, open **Output → FFmpeg Engine** to check the detected executable or enter its path.
3. Open StreamShadows. [Choose a source](docs/images/studio-setup.png) and allow the permissions you need. You can also click **Try a Muted Slate** to explore the studio without sharing your screen or camera. After enabling screen recording in System Settings, quit and reopen the app.

To check the download, save the ZIP and its matching `.sha256` file to the same folder and run `shasum -a 256 -c StreamShadows-3.6.1-mac-arm64.zip.sha256` there. For a newer release, substitute its filename.

Use a trusted FFmpeg build. StreamShadows connects to the server and supplies your stream key. FFmpeg sees a temporary loopback address and placeholder values for the key, server path and query. Prefer RTMPS to encrypt the connection. **Compatibility change.** Server URLs containing a username or password are blocked before publishing to keep credentials out of FFmpeg arguments. Saved addresses remain available for editing. Use a login-free server URL and a separate stream key. Login-only servers are unsupported.

### First launch

Downloaded builds are signed for development (Apple Development, team MJ53Q33F9P) and are **not notarized** by Apple, so Gatekeeper may block the first launch on your Mac. Verify the matching `.sha256` file first. Then unzip, move StreamShadows.app to Applications and open it anyway in one of two ways:

- On macOS 14, Control-click StreamShadows in Applications, choose **Open**, then click **Open** in the dialog.
- On any supported version, open StreamShadows once. When macOS says it can't verify the app, click **Done**, then open **System Settings → Privacy & Security** and click **Open Anyway** next to StreamShadows. macOS 15 and later no longer offer the Control-click route.

After that it opens normally. StreamShadows requires an Apple silicon Mac with macOS 14 or later. [Building from source](#build-install--run) skips this step.

## What's new in 3.6

- **Reconnect through longer outages.** A dropped stream keeps retrying for 5 minutes by default instead of giving up after five attempts. Choose 1, 5 or 15 minutes or Until I stop under **Settings → Broadcast → Keep trying for**. The transport bar, window subtitle and menu bar show the attempt and the time left. Local recording continues throughout.
- **Destinations retry on their own.** A dropped multistream destination keeps trying every 15 seconds for the same time while the other destinations keep streaming.
- **Know when something goes wrong in the background.** The menu bar shows RECONNECTING, OFFLINE, LIVE · RETRYING, LIVE · DEST LOST and REC STOPPED. Notifications and VoiceOver announcements cover dropped, reconnected and ended streams, lost destinations and recordings that stop on their own. An optional alert sound is off by default.
- **Long broadcasts no longer use more and more memory.** Memory used to grow by about 1 GB an hour in a two-destination test at 3 Mb/s. The same test now grows about 8 MB in an hour.
- **Steadier starts and stops.** A destination whose connection hangs is retried within about 20 seconds instead of showing Sending. The software (x264) encoder no longer fails at start with “Error muxing a packet”. Pressing Stop right after Record returns quietly to idle instead of leaving an unplayable take. Studio profiles now keep the reconnect window.
- **3.6.1 reliability and accessibility fixes.** Fragmented MP4/MOV recordings flush sooner to disk (~4.1 s vs ~6.5 s), mid-stream disconnects now report a lost connection instead of an initial connect error, route/replay pipe and teardown cleanup is tightened, and VoiceOver labels were refined for Library, Studio notices, Quick Actions and Updates.

Outages were simulated on this Mac with a local fault proxy. Real provider outages, Wi-Fi loss, real sleep, Notification Center banners and VoiceOver by ear were not checked. See the [Crucible Round 2 report](.ai-learning/CRUCIBLE_2026-12-16_R2.md) (and [Round 1](.ai-learning/CRUCIBLE_2026-12-16.md)) for tests, soak results and known limitations, the [3.5 audit](.ai-learning/REVIEW-3.5.0.md) for the previous release, or browse the [release history](CHANGELOG.md).

## Using the studio

- **Settings window.** Press **⌘,** for General (appearance, layout, guides, performance mode), Broadcast (preflight review, stop confirmation, automatic reconnect, hiding the app from capture), Shortcuts and Updates.
- **Toolbar and transport bar.** The window toolbar holds the Studio tools, Library, Replay and Schedule, Quick Actions and the inspector. The transport bar shows **LIVE**, **REC** and timers in words and keeps Record and Go Live together.
- **Safe stop.** Ending a broadcast that has been live for 10 seconds or more asks first and names the destinations that will see it end. Canceling a start or a reconnect never asks, and global shortcuts stop at once. Turn the question off under **Settings → Broadcast**.
- **Sleep and wake.** A recording pauses when the Mac sleeps, so the file has no frozen gap; resume with **⌘⇧P**. A reconnecting stream gets its full reconnect time again after wake, and capture restarts if it stopped.
- **Quitting while saving.** If a recording drive stalls, quitting waits at most two minutes and offers **Quit Without Waiting** after 15 seconds. The unfinished take stays recoverable in Library.
- **Library.** Move recordings and interrupted takes to the Trash (with confirmation, never permanent), and cancel a recovery at any time. The original file is never changed.

## Studio tools

Press **⌘K** to open [Quick Actions](docs/images/studio-actions.png). Type a scene, tool, or platform name. Use ↑ and ↓ to choose a result, Return to run it, or Escape to close. Searching for a service opens its [connection settings](docs/images/studio-connection.png) without enabling it. Searching for “go live” opens Preflight.

Open **Studio** in the toolbar or use the Studio menu in the menu bar. If [several messages](docs/images/studio-recovery.png) arrive together, choose **View All** to review them individually.

| Tool | What you can do |
| --- | --- |
| [Preflight](docs/images/studio-preflight.png) | Check capture, audio, connection settings and total upload rate. [Fix setup issues](docs/images/studio-review.png) directly from the list. **Test Encoder** runs a local H.264/AAC encode with synthetic video and audio. |
| Settings (⌘,) | Choose an appearance, change the layout, configure guides, require preflight before going live, ask before ending a broadcast, and manage shortcuts and updates. |
| [Scenes](docs/images/studio-scenes.png) | Add and arrange layers, create a [muted slate](docs/images/studio-slate.png), or save and reorder layouts. The first nine scenes get numbered shortcuts in their displayed order. |
| [Profiles](docs/images/studio-profiles.png) | Save, rename, replace and apply profiles for output settings, crop, mixer, replay length, reconnect settings, platforms and scene. Apply while idle. Each service keeps its current server and key. |
| [Recording](docs/images/studio-recording.png) | Schedule a recording, set an automatic stop for the current take, choose a low-storage warning, or start a 30, 60, 90 or 120 second replay buffer. |
| [Library](docs/images/studio-library.png) | Search and sort recordings, replays and interrupted takes. Press Space on a completed file for Quick Look or drag it into an editor. Right-click to rename, copy its path or move it to the Trash (Delete also works). Use Recover Copy for interrupted files; Cancel Recovery stops it safely. |
| [Performance](docs/images/studio-performance.png) | Check missed frames, render time, encoder drops and upload history. Performance mode limits the preview to 12 fps and 640 pixels on the long side. |
| Shortcuts (Settings) | See in-app shortcuts and enable optional global controls for recording, pause, replay, live, microphone and scenes. |
| Updates (Settings) | Check for a new release or opt in to updating on quit. Automatic updates check GitHub at launch and verify the archive hash, bundle ID, version and Apple signing team. The in-app updater keeps the previous bundle as a hidden backup. |

### Compose your picture

- **Focus the preview** with ⌘⇧F or a double-click. Focus temporarily hides the scenes, inspector and mixer. Leave it to restore your previous layout. For more space with audio controls still visible, use the [compact mixer](docs/images/studio-mixer.png).
- **Frame the shot** using the menu beside the grid. Combine rule of thirds, a 10% title-safe area and a centered 9∶16 crop guide. ⌘⇧G toggles the selected guides. ⌘⇧E saves the current preview as a PNG with composited layers, excluding guides and controls. The PNG uses preview resolution, up to 960 pixels on the long edge or 640 in performance mode.
- **Move the camera** in Screen + Cam by dragging its picture to a corner. It moves on release. Drop outside the picture to cancel. Right-click to change the shape, size, corner or mirror setting. The same options are in Sources.
- **Edit a scene** in Studio → Scenes. Select a layer, then drag it in the preview or use the position controls. Duplicate text and image layers, change the title style, and adjust width and opacity. Edits affect active outputs immediately. Click **Save Changes** before switching scenes to keep them. Undo and redo cover up to 50 layer and background changes in the open editor. Switching scenes or adding or removing a browser layer clears that history.
- **Choose a canvas** in [Output → Video quality](docs/images/studio-output.png). Switch between landscape and portrait to return to the last preset used in each orientation during this session. Portrait supports 720×1280 at 30 fps and 1080×1920 at 30 or 60 fps. **Crop screen to fill canvas** centers and crops the screen. Leave it off to fit the entire screen. All destinations and recordings share this canvas.

**Browser layers** show a 960×540 visual snapshot up to eight times per second. Use trusted HTTPS widgets that work without login, clicks, audio or camera access. StreamShadows keeps widget addresses in Keychain. Image layers refer to the selected file, so keep it in place.

**Instant replay** uses an additional encoder and up to 200 MiB of encoded media in memory. The preview header shows the buffered duration. Click it or press ⌘⇧S to save the most recent clip as MP4. For a shorter highlight, right-click the replay button or choose **Studio → Recording → Shorter Clip**. Depending on the buffer length and available footage, you can choose 10, 15, 30, 60, or 90 seconds. The beginning aligns to the preceding keyframe, so the clip may run a little longer. Saving a clip leaves the buffer running. The Library identifies replays by their original `Replay_StreamShadows_` filename prefix. Unsaved footage is discarded when you stop the buffer or quit.

**Recording protection** watches free space on the recording volume. The time remaining is an estimate based on average file growth. If free space falls to the greater of 150 MiB or five seconds of estimated writes, the app stops recording while the stream continues. Disk errors and sudden disconnects can still interrupt a take. If saving stalls for 15 seconds, a **Force Stop** option appears. Use it only for a stuck encoder, since it can leave an incomplete take. After an interruption, reopen the app or select the original folder in Output. Choose **Library → Recover Copy** to remux usable fragments and check the first video frame. The original stays in place. An empty file or a file without complete video packets may be unrecoverable.

**Scheduled recording** uses the current sources, format and default folder at the scheduled start. Leave the Mac powered on with the app running. Closing the main window leaves an armed schedule in the menu bar. A one-time schedule skips the save dialog and countdown. It will never stop an unrelated manual take. To stop a take already in progress, open **Studio → Recording → Automatic Stop**. Choose a delay from 5 minutes to 2 hours. The timer keeps counting during pauses. **Cancel Automatic Stop** leaves your recording running.

**Audio** offers a headphone monitor for the processed microphone or outgoing mix. To edit audio later, turn on **Add desktop and microphone tracks** in Output. A change to the audio output device stops monitoring. Check your headphones before turning it back on. The default stereo track is the mix. Two additional stereo tracks preserve the separate sources, including faders and mutes. Microphone, desktop and master mute settings survive a restart. Headphone monitoring starts off. Selecting a scene applies its saved microphone and desktop mutes.

During a multistream broadcast, the [NO OUTPUT indicator](docs/images/studio-no-output.png) appears after the last connection has stopped or failed. Open **Destinations** and retry a service while local recording continues.

The status strip shows preflight issues and effective video bitrate before going live, then send delay and connection health during a broadcast. Click **Destinations** to see which services are sending or [reconnecting](docs/images/studio-reconnecting.png). While streaming, only enabled destinations appear. Revealed credentials hide after 20 seconds, when you change panels or apps, and during streaming, recording or replay.

Addresses containing login information, queries or fragments are stored in macOS Keychain alongside the separately stored stream keys. Existing addresses migrate on launch after a successful Keychain write. If macOS reports that Keychain is locked, unlock it and reopen the app.

Single-destination hardware streams pace audio and video together through Wi-Fi slowdowns. When congestion keeps returning, the encoder can hold the bitrate below the rate that caused trouble for up to 90 seconds before trying a smaller increase. This can soften fine detail for longer after Wi-Fi recovers.

## Capturing a game

In [**Sources → Single Window**](docs/images/studio-window.png), filter by game or window title, then choose the window by name and dimensions. The picker includes windows on other Spaces. StreamShadows keeps the same window selected through title changes and resizing. After a Space change it refreshes the list and reconnects a replacement window when the running application and title identify exactly one candidate. If several match, select the intended window in the preview bar or Sources.

For exclusive fullscreen games that macOS exposes only as a display, choose **Full Screen** and select the monitor showing the game. Confirm the game appears in the preview before recording or going live. The refresh button in Sources updates screens and windows independently of camera and microphone discovery. If a source stalls, reselect the same display, window or camera to retry it.

## Capture and audio

- **Displays and windows** use ScreenCaptureKit. The source menu above the preview switches capture mode, display or window. **Hide StreamShadows from capture** is enabled by default for display capture.
- **Camera** uses AVFoundation with a preference for 1080p and a 720p fallback. Choose a rounded, circular or rectangular overlay, or use Camera Only. Minimizing or hiding the studio pauses preview rendering while active outputs continue.
- **Audio Mixer** shows peak levels in dB for desktop, microphone and master output. Click the percentage beside a fader to return it to 100%. Use **Mic FX** for a noise gate, microphone delay up to 300 ms and automatic desktop ducking while you speak. The compact mixer retains mute controls and the master meter.
- **Menu bar controls** let you pause a take, save a replay and cancel a schedule while the studio is closed. Quitting during an active session asks for confirmation and waits for recordings to finish saving.

## Record a high-quality video on Mac

1. In **Sources**, choose the screen, window or camera you want to record. Check the preview and enable the audio sources you want in the mixer.
2. In **Output**, choose a resolution and frame rate. **1080p30** works well for desktop tutorials. Choose **1080p60** for fast game footage. Under **Local Recording**, turn on **High-quality recording**. The app remembers your choice.
3. Click **Record** (⌘⇧R), choose where to save the file, then record. Use ⌘⇧P to pause or resume. Click **Stop Rec** when finished. **Output → Local Recording → Reveal Last** opens the saved file in Finder.

Recording works offline without a destination or stream key. You can also start a high-quality recording during a broadcast. The local file keeps the selected capture resolution and frame rate, including when X limits the live feed. The additional bitrate goes only to the local file. You can change recording quality before the next take.

With the Apple hardware encoder, high quality targets 12 Mbps at 720p30, 20 Mbps at 720p60, 24 Mbps at 1080p30 and 40 Mbps at 1080p60. Budget roughly **11 GB per hour at 1080p30** or **18 GB per hour at 1080p60**, including stereo audio. Actual size varies with the footage. With software x264, high quality uses CRF 16 and standard uses CRF 20. High quality also raises the AAC audio target from 192 to 320 kbps. MP4, MOV and MKV all support both settings. Standard is the default for new installations and upgrades.

## Starting a broadcast

1. Choose a source and check the picture and audio meters in the preview.
2. In **Destinations**, click **+ Add** to add any of the 17 supported services, then enable the platforms you want and paste each stream key. For services that assign per-account or per-session servers (such as X, Instagram Live, TikTok LIVE, LinkedIn Live, and Rumble), paste the assigned RTMP/RTMPS server URL as well. **Set Up Stream** takes you to any missing setting.
3. Press **Go Live**. With **Review preflight before going live** enabled in Settings → Broadcast, first choose **Review Live…** and then **Go Live** in Preflight. **Sending** means the encoder is sending frames. Confirm the preview and start the broadcast in the platform dashboard if automatic start is off.
4. For an interactive YouTube stream, select low or ultra-low latency in YouTube Live Control Room before going live. The app controls capture and encoder buffering. The platform controls viewer playback delay.

StreamShadows includes YouTube, Twitch, X (Twitter), Kick, Facebook Live, Instagram Live, TikTok LIVE, LinkedIn Live, Rumble, Steam Broadcasting, Vimeo, Restream, SOOP, CHZZK, Bilibili Live, Picarto and Custom RTMP(S). One live encoder feeds independent FFmpeg workers. The slowest peer can drop packets independently. Check your platform's account and ingest requirements.

When X is enabled, the shared live feed uses up to 1080p30 (or 720p60) and 128 kbps AAC. A simultaneous recording keeps the selected resolution and frame rate. With **Auto-reconnect** enabled before going live, a dropped multistream destination retries three times at once, then every 15 seconds on its own while the other feeds and local recording continue. A destination whose connection stops taking frames for 15 seconds counts as dropped, even if it never closes. It keeps trying for the time chosen under **Settings → Broadcast → Keep trying for** (1, 5 or 15 minutes, or until you stop; 5 minutes by default). After that, open [Destinations](docs/images/studio-disconnected.png) and click **Retry Destination**. You can also stop a single route or cancel its retry. The shared encoder stays running until you stop the broadcast. If the whole encoder exits unexpectedly, the app restarts it after 2, 4, 8 and then every 15 seconds for the same length of time, and the transport bar, window subtitle and menu bar show the attempt and the time left. StreamShadows posts a notification when the stream drops, reconnects or ends, when a destination drops or disconnects, and when a recording stops on its own. It asks for notification permission the first time you go live or record. VoiceOver announces the same events. An optional alert sound is off by default.

### If viewers see a growing delay

**Connection** opens **Output → Live connection**. **Send pace** shows seconds of video passed to FFmpeg per second of elapsed time. A reading near 1.00× means real time. **Send delay** includes the time spent waiting for the local handoff. YouTube measures arrivals farther downstream, so its stream health can differ from these local readings.

For a single hardware destination, **TCP queue** estimates how much stream time is waiting for transmission or acknowledgment. **Queue jitter** measures variation in that estimate. Each bar shows the highest queue reading in one second. After stopping, **Last stream** keeps the chart and session peaks until the next manual start or app exit. A dash means a measurement is unavailable.

If YouTube reports that data is arriving faster than real time, choose **Connection → Copy report** while the warning is visible. The down and up arrows count observed reductions and increases in the video target. The report includes the lowest target and how many sampled seconds reached 150 ms of queued data. It copies numeric readings to the clipboard and excludes stream keys, addresses and logs. After stopping, use **Output → Last stream → Copy report**.

The hardware publisher paces timestamped packets and sheds stale video until the next keyframe when the local queue exceeds its budget. **Ultra-Low** targets 1-second keyframes and a 500 ms budget. **Balanced** targets 2-second keyframes and a 1.2-second budget. The software x264 publisher also keeps source timestamps across low-frame-rate footage and pauses.

Check for [**Uplink limited**](docs/images/studio-uplink-limited.png), **Queue spike**, or **Sending fast**. The encoder can reduce bitrate while keeping the selected resolution. On shared Wi-Fi, pause background uploads and compare the graph with YouTube’s warning time. **Output → Stream logs** records bitrate changes. See the [2.7.1 Wi-Fi test results](docs/RELEASE-2.7.1-AUDIT.md) for the limits of local measurements.

For a game stream, 720p30 with the Apple hardware encoder is a tested starting point. The **Sending** indicator confirms encoder activity. Check the platform preview for the picture your audience receives. The local latency test measured the time from a generated frame to a decoded frame on the same Mac. Internet delivery and viewer buffering add further delay.

Run the local media checks with `STREAMSHADOWS_STRESS=1 swift test -c release`. Maintainers can build and verify the signed ZIP with `./scripts/verify-release-local.sh --extended`. The integration suite needs FFmpeg and ffprobe and uses loopback receivers and synthetic footage. `./scripts/measure-uplink-latency.sh` measures latency through a modeled congested uplink, and the [2.3.0 release audit](docs/RELEASE-2.3.0-AUDIT.md) explains how.

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘K` | Search Quick Actions |
| `⌘,` | Open Settings |
| `⌘⇧B` | Review Preflight |
| `⌘⇧O` | Open the recording Library |
| `⌘F` | Search the Library or Shortcuts pane |
| `Space` / `Return` | Preview or rename a selected finished Library file |
| `⌘⌥I` | Show or hide the inspector |
| `⌃⌘M` | Collapse or expand the mixer |
| `⌘⇧G` | Show or hide framing guides |
| `⌘⇧E` | Save the preview as a PNG |
| `⌘Z` / `⌘⇧Z` | Undo or redo a layer edit in Scenes |
| `⌘⇧R` | Start / Stop Recording |
| `⌘⇧P` | Pause / Resume Recording |
| `⌘⇧L` | Go Live / Stop Stream (asks first after 10 s live) |
| `⌘⇧M` | Mute / Unmute Microphone |
| `⌘⇧T` | Switch between full-screen and single-window capture |
| `⌘⇧D` | Cycle connected displays |
| `⌘⇧U` | Refresh displays and windows |
| `⌘⇧F` | Toggle Focus Preview |
| `⌘1`–`⌘9` | Switch between saved scene presets |
| `⌘⇧S` | Save instant replay |
| `⌫` | Move the selected Library item to the Trash (asks first) |

Global shortcuts use ⌘⌥⇧ with R, P, S, M, L or 1–9. Enable them under Settings → Shortcuts. The live shortcut follows your preflight setting. Stopping an active stream with a global shortcut always takes effect immediately.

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

To build Release, sign it and install it at `/Applications/StreamShadows.app` in one step, quit StreamShadows and run the install script. It swaps the app in place, so a Dock icon keeps working, keeps the previous copy until the new one is in place, and refuses to replace a running copy unless you pass `--force`. Set `INSTALL_DIR` to install somewhere else. It never touches your settings, Keychain items or recordings.

```bash
./scripts/install.sh
```

Run the test suite with Swift Package Manager.

```bash
swift test
```

## macOS Permissions

Use **Sources → Permissions** to allow only the devices you need. The preview also offers **Allow Screen Recording** or **Allow Camera** when the primary source needs access. The gear beside a permission opens the corresponding macOS privacy setting.

1. For screen or desktop audio, enable **StreamShadows** under **System Settings → Privacy & Security → Screen & System Audio Recording**. Quit and reopen the app after changing access.
2. Allow **Camera** for Camera Only or Screen + Cam.
3. Allow **Microphone** if you want to capture a mic. Check its meter before starting.

## Platform Setup Tips

- **YouTube**: YouTube Studio → Go Live → copy your Stream Key. Default server: `rtmps://a.rtmps.youtube.com/live2/`
- **Twitch**: Twitch Creator Dashboard → Settings → Stream → copy your Primary Stream Key. New setups use the encrypted ingest server `rtmps://ingest.global-contribute.live-video.net:443/app/`. Existing installations keep the saved server. Use **Destinations → Twitch → Reset** to select the current preset. To check the connection while your channel stays offline, follow [Twitch Inspector’s bandwidth-test instructions](https://inspector.twitch.tv/). Restore your regular key before a public broadcast.
- **X (Twitter)**: X Media Studio → Producer → Sources → create an RTMP source and paste both the assigned RTMP/RTMPS Server URL and Stream Key.

## Developer and release guide

For build options, architecture, regression tests, signing and packaging, see the [developer guide](docs/DEVELOPMENT.md). Changes by release are in the [changelog](CHANGELOG.md). See the [3.1.0 release audit](docs/RELEASE-3.1.0-AUDIT.md) for test results and limitations. The [QA report](docs/QA.md) indexes earlier measurements.

## License

StreamShadows is free and open source, released under the [MIT License](LICENSE). An optionally bundled FFmpeg binary keeps its own license.

## Continuous quality review

[Testing history and next experiments](.ai-learning/LEARNING_LOOP.md) · [Round 12 findings](.ai-learning/CRUCIBLE_2026-12-17_R12.md). Run `python3 -B .ai-learning/loop.py` to review open risks before contributing.
