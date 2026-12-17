# StreamShadows continuous review

**[Round 13 · Two local destinations](CRUCIBLE_2026-12-17_R13.md)** · Compare gaps on both receivers under matched CPU load with a tone, and check whether a new operator can distinguish a passing encoder test from adequate upload capacity.

**[Round 13 opening pass](CRUCIBLE_2026-12-17_R13.md)** · Use a local receiver with constrained throughput. Check whether a new operator can distinguish encoder success from safe upload capacity and recover without going live.

**Round 12 · 3.6.1 build 46** · [Review](CRUCIBLE_2026-12-17_R12.md). Run the 600-second two-receiver loopback on build 46 and compare family CPU, drops and child peak memory. Time the go-live and recording jobs on an isolated test copy.

**Round 11 · 3.6.1 build 45** · [Review](CRUCIBLE_2026-12-17_R11.md). Repeat late joins at a fixed CPU budget with a generated reference tone. Compare decoded coverage on both receivers and check pitch, missing samples and timestamps.

**Round 10 · 3.6.1 build 44** · [Review](CRUCIBLE_2026-12-17_R10.md). Repeat the concurrent rename on an exFAT volume and confirm the fallback keeps the other save. Keep the take recoverable when the volume cannot swap.

**Round 9 · 3.6.1 build 43** · [Review](CRUCIBLE_2026-12-17_R9.md). Test a second writer on removable storage during a split and inspect both outputs. Keep the other edit intact and confirm a retry can choose a new destination.

**Round 8 · 3.6.1 build 42** · [Review](CRUCIBLE_2026-12-17_R8.md). Interrupt the encoder during a split and decode both halves while the healthy receiver continues. Preserve the prior take and report any gaps or audio drift.

**Round 7 · 3.6.1 build 41** · [Review](CRUCIBLE_2026-12-17_R7.md). Throttle one route and compare the reported stage with the other receiver and local recording. Keep latency bounded and ensure pause and restart leave no stale counters.

**Round 6 · 3.6.1 build 40** · [Review](CRUCIBLE_2026-12-17_R6.md). Repeat with a throttled receiver and measure end-to-end latency independently on both routes. Keep the pending queue bounded and require current frames on the unaffected route.

Run `python3 -B .ai-learning/loop.py` from the project root to see the next experiments. Start with the first unresolved user risk. Read the cited evidence and [existing lessons](LEARNINGS.md) before changing code. Priority reflects the latest evidence for each case. This plan is separate from the two human scorecards.

## Run a review

1. Repeat the failure or measure a baseline with generated data and isolated storage. Record hardware, load, build and the success condition. Keep credentials, local paths and personal media out of notes.
2. Add a failing regression, make one change and repeat it. Check a neighboring workflow for unintended effects. Preserve failed approaches and the reason a change helped or was rejected.
3. Record the results in a new Markdown file here. Separate direct observations from explanations that still need testing. Include the command, fixture size, distribution, limitations, rollback condition and next comparison.
4. Run `python3 -B .ai-learning/loop.py --draft` and save stdout as a new JSONL draft in workspace scratch. It clears values, results and evidence, carries forward planned experiments and sets the checked-out revision. Use the revision actually tested and describe any uncommitted change in the note.
5. Complete each row. Cite a local Markdown filename in `evidence`. Record a nonnegative measurement or `null` when unmeasured. Set status to `blocked`, `regressed`, `open`, `pending` or `passed`. Give a specific lesson, next intervention and check that could rule it out. Add a new case on its own row when a different risk emerges.
6. Run `python3 -B .ai-learning/loop.py --append "$DRAFT"` with DRAFT pointing to the reviewed file. Inspect the Git diff and rerun the plan. Keep the notes and measurements in the same commit. CI validates structure and runs the regression tests. It does not certify that an observation is true.

## How results change the next run

Each blocked fixture stays visible until a measured pass matches its metric, unit, direction and fixture. A pass on a second fixture cannot clear the first. Use the listed round and note to recover the original conditions. A numerical change in the wrong direction prompts a repeat under matched conditions. It does not prove a regression by itself. A changed metric, unit, direction or fixture suppresses the delta. Use a new fixture label for a different workload, test duration, sample size, host class or profile. Do not remove or rename a case to clear its history. Keep skipped cases pending. Only humans assign product and release scores.

## Five experiments from round 4

| Pass | Improvement to investigate | Check before adopting it |
| --- | --- | --- |
| Destruction | Simulate a slow encoder and a slow local receiver independently. | Compare pre-encode replacements with send drops, packet age and audio drift. |
| Reconstruction | Cycle mic authorization denial and release on an opt-in test device with no live route. | Trace Core Media allocation counts before start, after stop and after reopening the studio. |
| Acceleration | Compare software and hardware encoding with the same synthetic scene and cadence. | Check p95 capture-to-send delay, drops and decoded timestamps before any buffering change. |
| Refinement | Navigate a failed destination from preflight to its setting using only the keyboard. | Verify the other route stays live and the spoken status identifies which route failed. |
| Certification | Rotate MP4, MOV and MKV during a four-hour private loopback run. | Verify independent playback, pause boundaries, finalization and no leftover child processes. |

[Round 4 evidence](CRUCIBLE_2026-12-16_R4.md) · [Append-only observations](experiments.jsonl) · [Open work](IMPROVEMENT_BACKLOG.md)

## Five experiments from round 5

[Evidence and remaining risks](CRUCIBLE_2026-12-16_R5.md). Run the ranked plan first to see any earlier blockers.

| Pass | Next experiment | Decision check |
| --- | --- | --- |
| Destruction | Throttle one local receiver and then only the encoder on the same generated input. | Attribute frame replacements to the correct stage and verify the other route stays current. |
| Reconstruction | Repeat silent slate, narration and mute transitions on a dedicated audio test device. | Verify session teardown and compare Core Media allocations after ten cycles. |
| Acceleration | Compare hardware and software encoding under identical receiver pressure. | Measure capture-to-send p95, replacement count and audio drift together. |
| Refinement | Minimize during preflight, restore, dismiss and retry using only keys. | Require a single dialog and return focus to preflight, recording minimized time separately. |
| Certification | Rotate all three formats over four hours on local receivers with controlled interruptions. | Decode every segment and confirm pause boundaries, timestamps and child cleanup. |
