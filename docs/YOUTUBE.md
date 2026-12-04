# Measuring YouTube stream delay

Two clocks matter during a game stream. StreamShadows can time the trip from a changing picture on your Mac through H.264, a local RTMP connection and a decoder. A viewer also waits for the upload, YouTube’s transcoding and the player’s buffer. Measure both if a stream starts promptly and drifts behind during play.

## Before a stream

1. In **Sources**, select the game window or its display. Move something in the game and watch the preview. With two monitors, check the monitor name and position.
2. In **Output**, choose the Apple VideoToolbox encoder and the resolution and frame rate you can sustain while playing. Start with one destination when diagnosing delay. Each additional destination sends a separate copy over your upload.
3. In YouTube Live Control Room, open your stream’s **Stream settings** and choose its latency before starting. **Low** balances responsiveness and buffering. **Ultra low** is useful for live conversation on a steady connection. [YouTube’s latency settings](https://support.google.com/youtube/answer/7444635)
4. Test with movement and audio typical of your game. A static title screen gives little information about capture load during a battle. Watch the platform’s stream-health messages as well as the encoder in StreamShadows. [YouTube’s encoder guidance](https://support.google.com/youtube/answer/2853702)

## Test the local encoder

With recording and streaming stopped, open **Output → Local latency check** and click **Run local check**. StreamShadows sends eight synthetic picture changes and silent audio through the selected output configuration to a decoder on this Mac. Read the median and slowest change. The test runs without a platform stream key. Repeat with the same preset, encoder and game load to compare sessions.

![The Output inspector with the local latency check in the native Mac studio](images/studio-output.png)

## Read the studio during a broadcast

The live strip reports recent encoded output when FFmpeg provides a byte counter. Its graph compares that output with the target video bitrate. When a running total is the only rate available, the label reads **Average bitrate**. Recent frame cadence and input drops help distinguish an encoder that is falling behind from a lost capture source. Click the health indicator for the relevant source, output or destination settings. For a multistream, check each platform’s dashboard to see what it received.

## If the picture falls behind

| What you see | What to check |
| --- | --- |
| Game motion freezes in the studio preview | Open **Sources** and reselect the game. For exclusive fullscreen, try the game’s display. Verify that the selected source reports video. |
| The preview moves but the encoder loses frames | Open **Output** to check the encoder and logs. Compare a shorter run with simultaneous recording turned off, then repeat with the same scene. Reduce capture size or frame rate before the next broadcast if the problem follows load. |
| Studio output stays healthy but YouTube reports an ingest warning | Compare the upload capacity with the combined output to every destination. Check YouTube’s dashboard for its specific warning. Confirm the actual picture in its preview. |
| The platform preview is current but one viewer trails behind | Use the player’s Live control to return to the live edge. Compare another viewer on a separate device before changing encoder settings. |

## Compare the audience experience

Use a private or unlisted test broadcast configured like the real one. Put a running timer in the captured picture and watch the player on a second device at the live edge. Photograph the source and playback timers together so the devices do not need synchronized clocks. Subtract the two readings. Repeat with the same scene, network, player, encoder and YouTube latency setting at startup and after sustained gameplay. Compare medians across multiple readings and keep the worst observation alongside each median.

This is the measurement to use for a claim about viewer delay. The local figures and their workloads are recorded in the [release audit](RELEASE-2.1.0-AUDIT.md).
