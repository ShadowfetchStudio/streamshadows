## ShadowCode Product Excellence Score

[Round 13 · recovery evidence](CRUCIBLE_2026-12-17_R13.md) · The encoder test and local recovery passed. A 105 ms video interval still appeared on the healthy receiver. First-use upload decisions and five human task timings remain pending.

Use this 100-point standard for product reviews and substantial workflow changes across workspace repositories. Score each category directly up to its cap. Feature count earns zero points. Never normalize missing evidence into a higher score.

| Category | Points | Evidence to collect |
| --- | ---: | --- |
| Workflow efficiency | 25 | Steps, switches, repetition and elapsed time for five core jobs, both new and returning users |
| Usability | 20 | Whether users can find the next action and recover from mistakes |
| Reliability | 15 | Persistence, cancellation, permissions, data protection and failure tests |
| Performance | 15 | Comparable startup, latency, memory, CPU and workload measurements |
| Visual craftsmanship | 10 | Hierarchy, spacing and native behavior in compact, light and dark states |
| Distinctive value | 10 | Demonstrable recurring benefits compared with credible alternatives |
| Accessibility | 5 | Keyboard completion, assistive labels, contrast and motion |

Record before and after scores, evidence and unknowns in the project's version-controlled learning notes. Treat scores as judgments. Mark untested categories pending. A serious security or data-loss issue blocks release regardless of total. Review engineering, product design and clean-user experience separately. Apply native conventions, reduce workflow effort and protect performance before adding features or decoration. Preserve user choice, open-source licensing and affordable operation.

Use these directions as hypotheses to test. StreamShadows should simplify professional broadcasting. ClipShadows should minimize capture and retrieval interruptions. VoiceShadows should make accurate voice input feel native. SnapShadows should shorten capture through editing and sharing. WireShadows should reduce news overload. ShadowCode should simplify collaboration between independent agents.

# StreamShadows review · 3.3.0 (fd685ca)

The standard also lives in the parent workspace guide so the same rubric applies when another product is reviewed.

| Dimension | Baseline points | Reason |
| --- | ---: | --- |
| Workflow | 18/25 | Preflight sends every service to a generic list. Finding two incomplete services takes repeated navigation. |
| Usability | 15/20 | Setup buttons, menu availability and error recovery disagree. The disabled menu gives keyboard users no next step. |
| Reliability | 13/15 | [Release evidence](../docs/RELEASE-3.3.0-AUDIT.md) covers an hour of media. Test results in Preflight can outlive the encoder selection. |
| Performance | 12/15 | The last release passed congestion tests. Cold launch variance, RSS and energy measurements need more work. |
| Visual craftsmanship | 9/10 | Clear preview hierarchy, restrained color, system controls. The setup summary repeats generic dashboard advice when capture is blocked. |
| Distinctive value | 8/10 | Independent routes, a local slate and local recording make private rehearsal practical. |
| Accessibility | 4/5 | Semantic state labels and keyboard navigation. Field targeting and real VoiceOver use need verification. |

Baseline **79/100**. This is a qualitative review. The old design-only rating and the weighted score measure different things.

## Competitive evidence and decisions

- [Ecamm Preview](https://support.ecamm.com/en/articles/5256618-ecamm-preview-mode) separates editing from what viewers see. [Customer reviews](https://www.capterra.com/p/196795/Ecamm-Live/reviews/) praise approachable setup and describe some difficulty finding windows. Keep fixes close to the preview. Ecamm's independent preview and program workflow remains stronger for live composition.
- [Wirecast Mac guide, output configuration](https://primary.telestream.net/pdfs/user-guides/Wirecast-14-User-Guide-Mac.pdf#page=77) illustrates service presets and resource costs. Preserve defaults, show the missing input and keep aggregate upload visible. This older guide is a design reference, not a current feature benchmark.
- [Restream's recording workflow](https://support.restream.io/en/articles/5028560-record-without-going-live) makes private practice easy. Preserve independent Record and Test Encoder paths even with no destination. [Ecamm's Instagram walkthrough](https://support.ecamm.com/en/articles/3847198-streaming-to-instagram-live-with-ecamm) illustrates that platform state still matters.
- [OBS community report](https://obsproject.com/forum/threads/obs-not-showing-stream-destinations.194887/) illustrates confusion between a connected account and an available destination. It is one report, not prevalence data. Show the failing service and use [Apple's contextual feedback guidance](https://developer.apple.com/design/human-interface-guidelines/feedback/). Local checks cannot guarantee provider acceptance.
- Competing products were researched through public material. No unsupported head-to-head speed, market or preference claims. The opportunity is a direct path from a failed check to a secure editor, with no automatic broadcast.

## 3.4.0 review · December 15, 2026

**88/100**. Workflow 22/25, usability 18/20, reliability 14/15, performance 12/15, visual craftsmanship 9/10, distinctive value 9/10, accessibility 4/5. Feature count 0. Credit the shorter correction path, simultaneous error visibility, keyboard access and scoped encoder evidence. Keep performance and visual scores unchanged. Assistive technology and external providers need broader validation.

### Five workflows

Action counts measure the route to the stated endpoint. Exclude typing, platform sign-in and system permission prompts. Earlier counts are traced from fd685ca. The new key flow was exercised in the native app. Other paths rely on synthetic tests and code review.

| Job | First use | Returning operator | Evidence |
| --- | --- | --- | --- |
| Set up a broadcast | With capture ready and no services, Set Up Stream → enable YouTube reaches the secure field in 2 clicks, formerly 4 including disclosure and field click. | From an incomplete service in Preflight, 3 clicks become 1 plus any scrolling saved. Multiple blockers appear together. | [Guided editor](../docs/images/studio-guided.png), InspectorPresentationTests |
| Rehearse privately | Choose a muted slate and test the encoder without accounts. | Open Preflight with ⌘⇧B. Recheck after changing the preset. The result is tied to the tested inputs. | Native 1080p H.264/AAC check, EncoderCheckInput test |
| Change scenes and monitor sound | Choose a scene and check meter labels, mute and gain. | One scene shortcut or Quick Actions. Gain reset and monitoring remain available. | StudioExperienceTests, MixerPresentationTests, [mixer](../docs/images/studio-mixer.png) |
| Record, save a replay and recover | Choose Record without a destination. Find interrupted takes in Library. | ⌘⇧S saves a buffered clip. Library recovery keeps the original. | WorkflowTests, LibrarySafetyTests, signed encoder checks |
| Recover a failed output | Open Destinations when an output stops. Retry just the affected service. | A working peer can continue. Stop confirmation belongs to its session. | StopConsentTests, publisher restart and slow-peer tests |

### Three verification passes

1. Engineering. 34 baseline and 72 focused checks passed. The local signed extended suite ran 241 tests with zero skips or failures in 878.44 s including the previous signed release upgrade and 65.84 s mixed media. 1080p30 congestion over 180 s measured 270 ms median, 530 ms p95, 2 drops. Slow-peer p95 was 228 ms with zero drops. Recovery p95 was 979 ms with 15 drops. These are local fixtures. The prior hour-long run belongs to 3.3.0.
2. Product. Reviewed [the previous sheet](https://github.com/ShadowfetchStudio/streamshadows/blob/v3.3.0/docs/images/studio-review.png), [new sheet](../docs/images/studio-review.png) and compact dark editor. 28 visual references passed. A generic disabled button gave no correction path. The new button names the next action and leaves alternative corrections accessible. A stale banner was avoided by showing current validation in the editor.
3. User experience. A separate signed-for-testing app identity with fresh preferences and muted slate inputs opened offline. Set Up Stream, enabling YouTube, closing the editor, Preflight, Test Encoder and Set Up YouTube were exercised. macOS reported focus on the secure key editor both after enabling and after correction. The test service was turned off before quitting. No external stream, account, real key or permission change was needed.

### Performance, safety and distribution

On the 24 GB Apple silicon Mac, one isolated muted-slate comparison measured 1.243 s → 0.622 s to first window, 128 → 60 MiB RSS at the second sample, and 0.12 → 0.22 CPU seconds over 30 seconds. The process was launched twice with different fresh identities under variable load. No speed or energy improvement can be attributed to the changes from these samples. Mixer/gate/prefix microbenchmarks measured 4.85/0.42/3.68 ms before and 2.61/0.37/3.19 ms after. The review removed repeat profile computation within a preflight pass. GPU and power use, lower-memory Macs, physical devices, live provider acceptance, older OS versions and a human VoiceOver session remain unverified. Repeat controlled runs before optimizing the media pipeline.

The MIT project still has no third-party Swift package dependencies. FFmpeg remains separate with its own build-dependent licensing. No storage migration, change to Keychain identity or new network service. Keep login credentials out of custom server URLs because FFmpeg arguments can expose them. Both active bundles match the signed package. Private backups under dist/rollback-before-3.4.0 include both previous bundles and a preferences export. Apple Development signed, not notarized. The ZIP SHA-256 is `f8fafb271e698bad08d793a4d85a2b0cf594a5da9142d0e5636a2ba785f7a0da`.

## 3.5.0 review · December 15, 2026

[Scorecard, workflows, measurements and failure history](REVIEW-3.5.0.md). Standing score 88 → 89. Direct command routing and faster retrieval help operators. Two intermediate mux errors remain unexplained despite four subsequent matrix passes. The separate initiative assessment uses its own weights and scores 83 → 87.
