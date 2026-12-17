# StreamShadows · ShadowCode Product Excellence Score

**Hypothesis** — Can someone prepare a professional broadcast without complex setup?

Baseline `545bae2` to 3.6.1 build 44. [Measurements and limitations](CRUCIBLE_2026-12-17_R10.md).

## Five workflows

Use the same starting state and success condition across revisions. Record completion, actions, context switches, elapsed time, mistakes and recovery in each cell or linked run log.

| Task | New before | New after | Returning before | Returning after |
| --- | --- | --- | --- | --- |
| Configure a destination | pending | pending | pending | pending |
| Rehearse privately | pending | pending | pending | pending |
| Switch scenes and check sound | pending | pending | pending | pending |
| Save and recover a replay | pending | pending | pending | pending |
| Retry one failed output without interrupting another | pending | pending | pending | pending |

## Evidence and points

Feature count earns 0 points. Give each score a reason and a reproducible reference.

| Category | Cap | Before | Before evidence | After | After evidence |
| --- | ---: | ---: | --- | ---: | --- |
| Workflow efficiency | 25 | pending | | pending | |
| Usability | 20 | pending | | pending | |
| Reliability | 15 | 10 | Round 9 baseline | 11 | The recorder swaps a new take into place in one step and returns any file another app saved there after the check. |
| Performance | 15 | 4 | Prior launch samples | 4 | Faster replacement on a once-per-take path; no user-facing improvement established |
| Visual craftsmanship | 10 | pending | | pending | |
| Distinctive value | 10 | pending | | pending | |
| Accessibility | 5 | 1 | Named controls | 1 | Repeated AX checks, full keyboard and speech pending |

## Review record

[Ecamm Live](https://support.ecamm.com/en/articles/6931546-ecamm-s-built-in-internet-speed-test) connects upload capacity to practical streaming choices. StreamShadows uses local pipeline measurements to guide troubleshooting without sending an external speed test. A timed comparison remains pending.

- Engineering evidence comes from [round 10](CRUCIBLE_2026-12-17_R10.md). Volumes that cannot swap files, such as exFAT, still use the earlier replacement. A third save during the swap back can still be lost. The new take no longer inherits the prior take’s permissions or tags. Physical uplink congestion and microphone-enabled teardown remain unverified.
- Design sample covers one repeated interaction. Command-Shift-G toggled the guide action and restored it. The slate test disabled both audio inputs.
- Clean-account and returning-user timing for all five jobs, appearance review and comparative evidence remain pending. The product score stays partial.
