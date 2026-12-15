# StreamShadows 3.3.0 review

## Scope and starting point

Baseline a58847a, 3.2.0 build 31 on the release Mac. The original public download was 3.1.1. The studio is designed for someone operating a live stream, recording locally, or doing both in the same window. Preserve the 900 × 640 minimum, macOS 14 support, media formats, Keychain services and preference keys.

1. Inspect the signed app, synthetic reference images, native accessibility tree and project history. The 42 selected baseline UI, lifecycle and benchmark tests passed. Rendering the content outside a scene raised a SceneStorage warning.
2. Review the studio from four perspectives. Fix hierarchy, state accuracy, keyboard behavior and long-session readability.
3. Exercise the integrated UI, release package, upgrade, performance and an hour of mixed media before installation and publication.

| Perspective | 3.2 / 10 | Main concern |
| --- | ---: | --- |
| First-time Mac user | 6 | Blue labels, controls and selections all compete. Permission actions are inconsistent. |
| Live operator | 7 | Status and controls occupy separate rows. A disconnected stream can still be called Live in the window title. |
| Audio operator | 6 | Segmented peaks attract constant attention. Very loud peaks round up to full scale. |
| Keyboard and low-vision user | 6 | Tiny captions, color-only distinctions and missing route states increase the effort of monitoring. |

These scores are design judgments. The tests and timing measurements below provide separate evidence.

## Design review

| Perspective | 3.3 / 10 | Visible result | Remaining limitation |
| --- | ---: | --- | --- |
| First-time Mac user | 8.5 | [Setup](images/studio-setup.png) puts the capture choice, permissions and next actions together. Native button treatment leaves one clear primary action. | The inactive window mutes switch colors. |
| Live operator | 9 | [Live](images/studio-dark.png) gives about 40 points back to the monitor at 1220 × 780. [Compact](images/studio-compact.png) separates transport and measurements while recording. | Multiple simultaneous alerts still cost preview height. |
| Audio operator | 8.5 | [Mixer](images/studio-mixer.png) distinguishes suspended inputs. The expanded mixer has continuous meters, threshold marks and peak readings. | Listening fatigue and real microphone response need a human session. |
| Keyboard and low-vision user | 8 | [Quick Actions](images/studio-actions.png) indicates Return. State labels, checks and numeric peaks supplement color. | Compact helper text is still dense. An assistive technology user should check the experience. |

Compare [original dark studio](https://github.com/ShadowfetchStudio/streamshadows/blob/a58847a0f047e2f0eb596a1d3dec192fdcddaecb/docs/images/studio-dark.png) and [original light studio](https://github.com/ShadowfetchStudio/streamshadows/blob/a58847a0f047e2f0eb596a1d3dec192fdcddaecb/docs/images/studio-light.png) with [dark](images/studio-dark.png) and [light](images/studio-light.png). These are synthetic content renders. Native title bars and sheets need a separate running-window check. The ratings describe this reviewer's judgment of long-session use, not an eight-hour human study.

## Findings and coverage

| Surface or subsystem | Reproduction or risk | Repair and evidence |
| --- | --- | --- |
| Window, menus, status item and shortcuts | High. Request Stop after 11 seconds, reconnect, then start another session. Two assertions failed on the baseline. | The consent stores the original start date, expires on state changes and rechecks the session in the action. StopConsentTests, LifecycleSafetyTests. Explicit global shortcut behavior is unchanged. |
| Status, preflight, destinations and output | High. Lose every route and compare title and stop text. A single output has no route dictionary. | Title and confirmation reflect [no output](images/studio-no-output.png). Route announcements handle one output and multiple retries. StudioSnapshotTests, StopConsentTests. |
| Sources, camera, window, layers and scenes | Medium. Competing selection fills and unclear permission actions. | Muted selection with glyphs, clear setup actions and a blank slate entry point. [Window](images/studio-window.png), [camera](images/studio-camera.png), [scenes](images/studio-scenes.png), [portrait](images/studio-portrait.png), [focus](images/studio-focus.png). Hardware permissions and physical devices remain manual. |
| Mixer, monitoring and effects | Medium. Peaks just below full scale rounded to zero. | Calibrated text, separate full scale and overload states. MixerPresentationTests and AudioTimingTests. No change to signal processing. |
| Keychain, Settings, credential visibility and diagnostics | High. Move focus away from revealed fields, switch tabs, edit adjacent fields and rotate logs. | Gate reveal on focus and encoding state. InspectorPresentationTests and StudioSnapshotTests. Browser addresses and keys retain existing Keychain storage. No migration. |
| Record, schedule, replay, library and recovery | High. Delete with search focused, change a take during confirmation or start recovery while moving it. | Scope Delete to the list, revalidate the file, serialize conflicting actions and explain missing FFmpeg. LibrarySafetyTests and LifecycleSafetyTests use synthetic files and an injected mover. Finder Trash and real user recordings were excluded. |
| Tools, profiles, commands and appearance | Medium. Snapshotting outside a scene warned about SceneStorage. Old shortcuts and workspace pictures showed the same page. | Scene restoration moved to the window. Render the actual Settings panes. Inspect [profiles](images/studio-profiles.png), [general](images/studio-workspace.png), [shortcuts](images/studio-shortcuts.png), [recording](images/studio-recording.png) and [performance](images/studio-performance.png). |
| Capture, scheduling, browser process, sleep, shutdown, files and storage | Lifecycle races, disk full, invalid media and cancellation. | LifecycleSafetyTests, CapturePipelineTests, Studio3Tests and publisher fixtures. Hardware sleep, device unplug and filling the real volume are excluded. |
| Publisher, queue, audio clock, encoder and reconnect | Backpressure, drops, skew and orphaned workers. | Extended suite uses generated inputs, local receivers and controlled congestion. No external broadcast, private endpoint or token. |
| Packaging, update and installation | Artifact mismatch, downgrade or wrong signer. | Verify SHA-256, bundle identity, hardened signature, both encoders and a disposable signed upgrade. Local rollback retains both prior bundles and a private preferences export. |

## Engineering choices

Follow [Apple toolbar guidance](https://developer.apple.com/design/human-interface-guidelines/toolbars) and [accessibility guidance](https://developer.apple.com/design/human-interface-guidelines/accessibility). Use system controls, text styles and native window chrome. Keep the picture surround neutral and the controls steady while levels move. Preserve macOS 14 compatibility and avoid layering another decorative capsule around the controls.

No third-party Swift packages or bundled FFmpeg. The build used Xcode 27.1, Swift 6.4 and external FFmpeg 9.0.2. [Xcode support](https://developer.apple.com/support/xcode/), [Swift downloads](https://www.swift.org/install/macos/) and [FFmpeg releases](https://ffmpeg.org/download.html) were reviewed. Qualify newer tools and [FFmpeg security fixes](https://ffmpeg.org/security.html) separately before changing the shared machine. No global toolchain changes. Stream keys, paths and queries stay out of the encoder arguments. Existing custom URL login fields can reach FFmpeg arguments. Avoid embedded usernames and passwords. Prefer RTMPS. No notarization is claimed.

## Release evidence on the Apple silicon Mac

On December 15, 2026, the local extended run of `scripts/verify-release-local.sh --extended` with the signed 3.2.0 fixture, public version 3.1.1 and `STREAMSHADOWS_ENDURANCE_SECONDS=3600` passed 239 tests, 0 failures and 0 skips in 4,353.05 seconds. The signed build ran macOS 27.2.1 on a 12-core Mac with 24 GB RAM. A system CoreData service emitted AddressBook XPC diagnostics during the capture benchmark. No Contacts integration exists in this app. The checks passed despite the diagnostics.

- A 3,603.8-second synthetic 720p30 x264 test completed 57 sessions with two loopback publishers and simultaneous local recording, cycling MP4, MKV and MOV and alternating quality. 171 inspected files totaled 3,666,107,721 bytes. No DTS errors. 93 publisher frame drops total, 0–7 per session. First media averaged 123 ms, maximum 163 ms. Test RSS finished at 120 MiB, peak 297.6 MiB, peak child 112.8 MiB. Cumulative family CPU ended at 92.6% of one core. This measures the pipeline, not an hour of interactive UI use.
- Congested 1080p30 for 180 seconds produced 269 ms median, 510 ms p95, 909 ms maximum, zero reported drops. The slow-peer check produced 218 ms p95 and zero drops on the healthy path. The recovery fixture reported 5 drops and 1,025 ms p95. These are local simulations. Internet delivery and player delay vary.
- Release builds in isolated profiles launched a muted slate. Single first-window observations were 630 ms before and 661 ms after. Over the next 30 seconds the measured CPU time was 0.24 s versus 0.17 s and final RSS 125 versus 153 MiB. The second run overlapped build work. The extra memory and 31 ms difference warrant repeat sampling before drawing conclusions. The mixer, gate and packet-prefix microbenchmarks were 1.10 / 0.25 / 2.72 ms before and 1.18 / 0.28 / 2.25 ms after.
- The running QA app accepted ⌘K, search, Return to Preflight, Settings, ⌘W, mixer collapse and focus enter/exit with inspector restoration. A final visual inspection caught the Settings scene callback clearing the offscreen test selection. Fixed the fixture, regenerated all views and confirmed only two PNGs changed. Nine snapshot and accessibility tests passed again. All app inputs, scripts, executable and archive still matched the extended run's hashes.
- Both installed copies passed strict signature and encoder checks with identical executable SHA-256 `74562ac16f017c856e40509006fecf549029d2702b1ca3d545aba1267cb5fe17`. The ZIP SHA-256 is `9efdd6a3b4efaa16718d073c61852dc084cd090f0f932adcfa64f8eb4daf2880`. The private rollback folder under `dist/rollback-before-3.3.0` contains Applications 3.2.0 build 31, workspace 3.1.0 build 29 and preferences. Quit before restoring the corresponding signed bundle. Keep the current preferences unless restoring settings is also required. Keychain data and recordings were left in place.
- The first installed process did not show a window within the 10-second sampling period. A second launch of the verified executable from /Applications with muted slate overrides showed a window in 1.23 seconds. The installed bundle ID was com.shadowfetch.streamshadows. The process quit normally. First-run delay remains unexplained. No permission grants were changed.
