# StreamShadows · ShadowCode Product Excellence Score

**Hypothesis** — Can someone prepare a professional broadcast without complex setup?

Baseline `780a412` to 3.6.1 build 39. [Measurements and limitations](CRUCIBLE_2026-12-16_R4.md).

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
| Reliability | 15 | 7 | Prior replacement checks | 8 | Incomplete stages rejected, see engineering record |
| Performance | 15 | 4 | Prior launch samples | 4 | No matched improvement established |
| Visual craftsmanship | 10 | pending | | pending | |
| Distinctive value | 10 | pending | | pending | |
| Accessibility | 5 | pending | | 1 | Named control state transitions via AX, full keyboard and speech pending |

## Review record

- Engineering review covers package integrity. [Round 4](CRUCIBLE_2026-12-16_R4.md) records the control sample and limits.
- Design review covers open and dismiss preflight in slate mode. This does not establish complete first-use success.
- Clean account, returning user timing, comparative evaluation and full keyboard and VoiceOver checks remain pending.
