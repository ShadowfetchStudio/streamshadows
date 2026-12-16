# StreamShadows 3.5.0 · Engineering and product review

December 15, 2026. Compare 3.4.0 (360ac5b) with build 34 (app f877b26, tests c7b252f). One Apple silicon Mac, 12 cores, 24 GB, macOS 27.2.1, Xcode 27.1, Swift 6.4 and external FFmpeg 9.0.2. These are engineering judgments supported by fixtures. No recruited-user study or independent certification.

## Initiative assessment

| Category | Cap | Before | After | Basis |
| --- | ---: | ---: | ---: | --- |
| Workflow and usability | 20 | 17 | 18 | Settings search no longer opens Recording by mistake. A selected take can be renamed without opening a menu. |
| Reliability and correctness | 20 | 16 | 17 | Failed paired saves, peak under-reporting, stuck replay exports and exposed login arguments addressed. The intermittent local mux failure remains unexplained. |
| Performance and efficiency | 15 | 12 | 13 | Reusable Library index and fewer idle wakeups. Mixed launch and CPU samples. GPU and energy remain unmeasured. |
| Engineering and maintainability | 15 | 12 | 13 | Shared deadline, search control and immutable index with regression fixtures. StreamViewModel still coordinates many concerns. |
| Visual design and craftsmanship | 15 | 13 | 13 | Stronger search focus, legible supporting text and grouped shortcuts. No broad change to studio layout. |
| Product usefulness | 10 | 9 | 9 | Faster retrieval and more dependable monitoring. Login-only servers lose support. |
| Accessibility | 5 | 4 | 4 | Search, keyboard operations and semantic labels. Human assistive technology testing remains open. |
| **Total** | **100** | **83** | **87** | Feature count earns no credit. |

## Five cycles

1. **Discovery and engineering.** Reviewed the media, persistence, UI and distribution boundaries against the project history. Prioritized credentials and unfinished media above visual changes. Before debounce, mark which server or key is changing. Simulated failure of either store now leaves the affected field empty on relaunch. A deadline shared by recorder, export and recovery bounds the media wait to 120 seconds plus a one-second cleanup allowance. This does not bound every OS operation during quit.
2. **Workflow.** Fix command routing before adding controls. SettingsDiscoveryTests exercises 11 searches and checks that selecting a tab cannot start encoding. Search the 21 in-app shortcuts by task, category or symbols. Keep the global stop warning visible in the form. [Shortcuts](../docs/images/studio-shortcuts.png) · [Library](../docs/images/studio-library.png) · [Quick Actions](../docs/images/studio-actions.png)
3. **Stress and optimization.** A static offline scene was paying for periodic preview and mix work. Schedule a single coalesced preview on change and park a silent offline mixer. Preserve live timing and monitoring. Tests exercise bursts of 500 edits, changes after clearing, mute, source changes and peak retention. A steady amplitude of 0.5 should read approximately −6 dBFS. Early decay could display −7.
4. **Precision polish.** Rechecked light and dark Settings. The dark search prompt disappeared against an unpainted background in a reference render. Apply the adaptive canvas and secondary text color. Use one search field with keyboard focus, clear button and accessible label. Preserve the existing preview surround and native accent.
5. **Independent review and correction.** A separate read-only pass caught two cases after implementation. A folder scan error could be dismissed to reveal a false empty state. A reset following an interrupted write could miss a stored address. Separate scan and action error handling, and remember unresolved server writes through reset. Added targeted tests. A further argument review found URL login fields could reach FFmpeg. Reject them in setup and endpoint construction, retaining saved values for editing. Future support requires a protected authentication mechanism.

## Five workflows

Can someone prepare a professional broadcast without complex setup? These are reproducible task paths and test outcomes using the [3.4 baseline](PRODUCT_EXCELLENCE.md). Unless noted, a task stays inside the app. Human completion times and error rates were not measured.

| Task | New before | New after | Returning before | Returning after |
| --- | --- | --- | --- | --- |
| Configure a destination | Set Up Stream → enable service | Same two actions, embedded login blocked with remedy | Failed save could mix details | Re-enter only the missing field after reopening |
| Rehearse privately | Muted slate → Test Encoder | Same path with idle clocks parked | Search Settings could open Recording | ⌘K → Settings → Return opens General |
| Switch scenes and check sound | Pick scene, read decayed peak | Same path with retained peak | One shortcut, stale level possible | One shortcut, reset on source change |
| Save and recover a replay | Save then Library → Recover Copy if interrupted | Same path, scan errors persist through failure | ⌘⇧S, menu → Rename on finished file | ⌘⇧S, Return on selected finished file. Stuck export wait bounded |
| Retry one failed output without interrupting another | Open Destinations → Retry | Same per-service path | Peer can continue while retrying | Same behavior, reconnect preferences reachable via ⌘K |

## Evidence and points

The separate [standing product standard](PRODUCT_EXCELLENCE.md) uses the original weights.

| Category | Cap | Before | Before evidence | After | After evidence |
| --- | ---: | ---: | --- | ---: | --- |
| Workflow efficiency | 25 | 22 | Guided setup, indirect rename | 23 | Direct rename, targeted Broadcast commands |
| Usability | 20 | 18 | Actionable preflight, ambiguous Settings | 18 | Better discovery, login-only incompatibility |
| Reliability | 15 | 14 | Prior local stress suite | 13 | Two intermittent matrix failures, later passes |
| Performance | 15 | 12 | Repeated sorting, periodic idle work | 13 | Measured search and idle reductions |
| Visual craftsmanship | 10 | 9 | Native preview hierarchy | 9 | Refined search and supporting contrast |
| Distinctive value | 10 | 9 | Private rehearsal and independent outputs | 9 | Same capabilities preserved for key-based services |
| Accessibility | 5 | 4 | Keyboard setup | 4 | More keyboard routes, VoiceOver workflow unverified |

## Review record

- Engineering, failure tests and performance are detailed below and in [QA](../docs/QA.md).
- Product design, native fit and accessibility were checked through rendered states and keyboard behavior. Avoid inferring VoiceOver usability from labels alone.
- First use and returning use were modeled with isolated preferences and repeated launches. No live provider credentials were used.
- Alternative for private practice, reviewed in the [December 2026 comparison](PRODUCT_EXCELLENCE.md), was Restream recording without going live. Preserve the direct local Record path. No new comparative timing claim.
- Distribution uses the same bundle ID and camera, audio input and outgoing network entitlements. MIT application, no third-party Swift packages. FFmpeg is installed separately and retains its own licensing. No permission expansion or credential migration required for the upgrade.
- The largest remaining installation friction is Gatekeeper. Developer ID and notarization should precede a broader rollout. For active capture, measure GPU time and energy on another Mac before changing live scheduling.

## Reproduction and failure history

Run `scripts/benchmark-library.sh` with the 3.4.0 tag available. Three optimized runs include sorting and eight incremental name queries over 5,000 permuted synthetic recordings, excluding disk scans and drawing. The first series measured 193 → 40 ms median. The repeat measured 235/226/222 → 61/49/42 ms, about 78% lower median time. All runs returned 26,233 cumulative matches. Search remains linear per query and retains metadata in memory.

The initial extended run reported a mux error on the four-output 1440p60 fixture. The recording completed but one local receiver had no file. Testing paused during the later congestion simulation. A fixed delay could not establish readiness. Commit 5bc36b6 checks that the owned FFmpeg receiver has started listening before publication. It keeps disconnect, media, timing and decoding assertions. The independent rerun of 20 pipeline configurations and the protected command test passed in 195.62 s. This removes a timing assumption in the test. It does not prove the original failure's cause or establish real provider acceptance.

A subsequent extended run failed on a single 1080p60 software output with an encoder mux error and a missing audio end time. Its local recording completed. Receiver readiness alone is insufficient to explain these failures. Added diagnostics in 64ddb53. The next standalone matrix and protected-command checks passed in 203.84 s. The first successful signed extended run then passed all 256 tests in 931.02 s with no skips, including both previously failing cases, all preset matrices, protected-loopback checks, visual references, the prior GitHub download and a disposable upgrade from the signed 3.4.0 app. No media assertions were relaxed. The original cause remains open. Keep the first failing preset and receiver diagnostics if it returns. Rehearse critical broadcasts locally before going live.

Mixed media ran for 187.55 s across three cycles. Moving-source preview had 32 decoded frames, 23 distinct and zero drops. With local 1080p30 congestion over 180 s, latency was 168 ms median, 375 ms p95, 758 ms maximum, one drop. At 720p30, slow-peer p95 was 219 ms and recovery p95 was 1,082 ms, both with zero drops. Recovery p95 was higher than the prior 979 ms result. Single runs under variable host load do not establish a trend. Real services, hardware sleep, removable drive failure, human VoiceOver use, previous macOS versions and a full working day are unverified.

## Native validation and final retest

In the isolated muted studio, ⌘K → reconnect → Return opened Broadcast. Searching Settings opened General. In Shortcuts, ⌘F focused the field and “library rename” returned Rename with Return. Clearing restored the groups. The first accessibility pass exposed stale Preflight labels on filtered results. Switched row and scroll identity from position to command in f877b26. The rebuilt app exposed the General and Broadcast rows and selected Broadcast after Down. A subsequent automation timeout prevented rechecking the single-result reconnect label. This is not a human VoiceOver assessment.

On the next run the matrix passed but a software audio test lost its startup batch. Synchronizing only the first reader then exposed a missing restart marker. The fixture now waits for both test processes before timing audio and keeps the original blocked-write and sample-count assertions. Ten standalone repeats passed with first-picture latency of 129–138 ms. These are synthetic processes. A real, slow child can still exceed the live age budget.

See [four launches per version](PERFORMANCE_BASELINE.md). Median idle wakeups fell 94%. Median time to first window rose 74 ms, idle CPU time rose 24 ms per 25 seconds and final footprint rose 1.2 MiB. Individual results varied. Repeat with controlled OS cache and host load before attributing these differences to a release.

## Distribution result

The release gate after c7b252f passed all 256 tests with zero skips and failures in 945.55 s. Four consecutive matrices passed after the last mux failure. Mixed media ran 188.18 s. Congestion median/p95 was 200/424 ms with three drops. Slow peer p95 was 220 ms with zero drops. Recovery p95 was 1,051 ms with three drops. These figures supersede earlier runs for this package.

The signed ZIP matches both local installations. Both passed 720p30 H.264/AAC checks using VideoToolbox and libx264. The prior app and private preferences export are retained in ignored rollback storage. Apple Development signature, no notarization. Public distribution requires manual first-launch approval where prompted. Verification ran locally. SHA-256 `5b63971edde5bcc9c302f1d06489814e40faac70bb49f4340d55ddb47e8c78e5`.
