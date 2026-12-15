# As-built: Use the audio to choose between commands and on-screen names

**Shipped:** in PR #226
**Ticket:** NH-219
**Spec:** [2026-12-14-nh-219-acoustic-scoring-design.md](../specs/2026-12-14-nh-219-acoustic-scoring-design.md)

## Differs from the spec

- The spec says the feature ships off *unless* the benchmark shows a gain with no rise in false accepts. The benchmark did show a gain with no rise in false accepts: on the 514-file corpus at the merged head, 423 → 426 correct (82.3% → 82.9%), commands sent to the model 16.6% → 16.0%, stops 14 → 15 of 18, false accepts 7/76 both ways. But the gain is small (3 clips), so following the ticket's guidance it ships **off** (`acousticScoring: false`).
- The spec leaves the calibrated values open. They shipped as: `AcousticChoice.tokenBonus` 6 per token, `acousticMargin` 0 per frame, and `acousticRunnerUpMargin` 0.2 per frame. On the shadow sweep, a runner-up margin near 0 raised false accepts (7 → 9 to 11). A transcript margin below 0 bought at most 2 more correct clips, at the cost of 4 to 11 more wrong commands. The full curve is in the PR.
- The spec doesn't say what happens when an utterance joins held words, or when an attention word is set. As shipped, `runASR` skips scoring when `MergeBuffer` is still holding words from before a pause, because the merged command could be one that needs the exact words. With an attention word set, the scorer isn't created at all (no candidate carries the word). `MergeBuffer` gains a read-only `isHolding`.
- Stop phrases enter the candidate set only as stops, so only while a task runs. "cancel" in the global table no longer competes as a command.
- The spec says a candidate is refused when `CommandGrammar.allowsNear` is false. As shipped, that check reads the grammar's lowercased words, because screen names keep their case ("click Close"). Two of NH-191's other near-miss rules apply as well. A name that is hard to take back is refused through `inflectedRefuses` / `LabelAssigner.nearRefused` (Don't Save, Log Out, Restart, "Close…"). A phrase that runs a refused phrase's actions is refused too ("undo" in Mail is "undo send").
- `Sources/NoHandsMac/AppNames.swift` from the spec was not kept. App names come from NH-218's `KnownTargetSources` (a new `appNames()`: running, then installed, with display and bundle names), so the folders are listed once.
- Nothing is scored when the voice ended while NoHands was speaking or within `SpeakerRule.ownVoiceTail` after (`AcousticContext.speaking`, `SpeakerRule.isSpeaking` at the utterance's end, the echo check's own rule), so its own echo reaches the echo check as heard. The rescore closure gets the utterance's end for this.
- Nothing is scored while a task or a confirm waits for an answer (`AcousticContext.awaitingAnswer`), so "continue" still resumes a paused task and a question's answer reaches the model as heard.
- While a task runs, a transcript that NH-227 counts as a stop (`StopWords.isStop(_:busy:)`, "Aboard." for abort) is not scored, so it stays a stop.
- A candidate that clicks or drags by number, label or point is always refused, whether it came from the numbered table ("click 42") or from a screen name the grammar reads as a number ("click Seven"). A transcript the grammar reads exactly as a numbered click or pointer move ("Click on 5.") is never scored. A near miss of one is scored, but it can't become a numbered click. The number must be heard, because a numbered click presses whatever label or grid cell has it without a title check.
