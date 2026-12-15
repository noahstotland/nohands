# As-built: Start preparing a task while the user is still speaking, and let speech steer a running task

**Shipped:** in PR #229
**Ticket:** NH-227
**Spec:** [2026-12-14-nh-227-early-start-steering-design.md](../specs/2026-12-14-nh-227-early-start-steering-design.md)

## Differs from the spec

- **Added words join the goal as their own clause** (`goal. words`), so the guards' negation rule reads each utterance on its own: "No, close this window" allows a close, and a negation in the original request does not carry into the added words.
- **The first turn takes no nudge after an empty reply.** `ConversationTurns.first` now takes a note (for a correction heard before the first reply), so the loop sets the nudge only on a results turn, which keeps the first turn's resend byte-identical as before.
- **`VoicePipeline.config`, `executor` and `overlay` are internal** (were private) so the takeover watch can live in `VoicePipeline+Takeover.swift`.
- **The pipeline test for early start covers prepare and drop, not reuse by a task.** Whether the kept walk is served depends on the live notification watcher, which the test rig does not have; reuse is NH-200's tested rule.

- **Words the task ended before sending are held** and run after it as a new request; after a stop they are dropped. Only the newest such utterance is held (newest wins, as for held speech), so an older unsent one is lost although its row said `added to the task`. The spec did not cover a reply that ends the task while words wait.
- **A takeover while no reply streams pauses before the next turn** (the boundary checks again after the re-read), and once the conversation hands back to the classic loop a takeover stops the task. Held acts of a confirm turn do not run once a pause was asked for.
- **Preparing resets the runner's stop flag**, so a picture is taken after a stopped task.
- **The busy flag is read again a second after NoHands' speech**, so it does not stay set until the next utterance when partial transcripts are off.

## Left open

- Early start while an earlier utterance is still being processed: that utterance's end drops the newer prepared state, so the newer task reads the screen again (correct, just not faster).
- Added words reach the conversation's guards and turns, not the follow-up memory's goal (`runGoal`) or the classic loop after a hand-back.
- A steering utterance that arrives while the task waits for a question's answer or a yes is that answer, as before; it is never steering.
