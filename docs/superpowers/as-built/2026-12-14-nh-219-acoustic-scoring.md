# As-built: Use the audio to choose between commands and on-screen names

**Shipped:** in PR #226
**Ticket:** NH-219
**Spec:** [2026-12-14-nh-219-acoustic-scoring-design.md](../specs/2026-12-14-nh-219-acoustic-scoring-design.md)

## Differs from the spec

- The spec says the feature ships off *unless* the benchmark shows a gain with no rise in false accepts. The benchmark did show a gain with no rise in false accepts: on the 510-file corpus, 424 → 427 correct (83.1% → 83.7%), commands sent to the model 14.7% → 14.2%, false accepts 6/76 both ways. But the gain is small (3 clips), so following the ticket's guidance it ships **off** (`acousticScoring: false`).
- The spec leaves the calibrated values open. They shipped as: `AcousticChoice.tokenBonus` 6 per token, `acousticMargin` 0 per frame, and `acousticRunnerUpMargin` 0.2 per frame. On the shadow sweep, a runner-up margin near 0 raised false accepts (7 → 9 to 11). A transcript margin below 0 bought at most 2 more correct clips, at the cost of 4 to 11 more wrong commands. The full curve is in the PR.
