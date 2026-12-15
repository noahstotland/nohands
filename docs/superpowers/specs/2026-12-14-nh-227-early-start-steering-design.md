# NH-227: Start preparing a task while the user is still speaking, and let speech steer a running task

**Date:** 2026-12-14
**Status:** Shipped
**Shipped:** in PR #229, with changes: [as-built](../as-built/2026-12-14-nh-227-early-start-steering.md)
**Ticket:** [NH-227](https://github.com/noahstotland/nohands/issues/227)

## Goal

Today a task request does nothing until the utterance has ended, been recognized and left the merge window; only then
is the screen read and the model connection opened. Once a task runs, the user can only stop it: anything else waits
until it ends. Taking over the mouse or keyboard ends the task. The near-miss stop rule from NH-214 is not used by
the app, and a stop can wait up to 10 s behind an earlier utterance's speaker check (NH-220).

This ticket adds:

1. **Early start.** When the words still being spoken are clearly a task request, NoHands reads the screen, takes the
   screenshot (when the conversation loop sends one) and warms the model connection and prompt cache. Nothing runs
   and nothing is sent that the task would not send. When the final transcript is a task, it starts from that read
   if nothing on screen was notified as changed since (NH-200's rule); otherwise it reads again. Anything else drops
   the prepared state.
2. **Steering.** While a task runs in the conversation loop, an utterance that adds to or corrects it ("also cc Sam",
   "no, the second link") is sent to the model as the user's own words with the next turn. One that starts with a
   negation first cancels the step in flight. Anything else is queued as today. The classic loop keeps today's
   behaviour.
3. **Pausing on takeover.** In the conversation loop, the user's own key press, click, scroll or pointer move pauses
   the task. "continue" (or a synonym) resumes it with a fresh look at the screen and a note telling the model the
   user took over; anything else, or 60 s of silence, ends it as today.
4. **Target outline.** Before an element action runs, its target is outlined on the overlay for a moment. It adds no
   wait.
5. **Stop wiring.** Every stop check NH-214 listed knows when a task runs or NoHands speaks, so a near miss of a stop
   phrase ("Aboard.", "Hold.") stops a task then and does nothing special when idle. A stop is never held behind
   another utterance's speaker check.

## What gets built

### Core: `Sources/NoHandsCore/EarlyStart.swift` (new)

`EarlyStart.shouldPrepare(_ partial: PartialTranscript, mode: Mode, grammar: CommandGrammar, attention: AttentionGate,
macros: Macros, frontmost: String?) -> Bool`. True only when all hold:

- command mode;
- the stable words (all of them at a pause) address NoHands, or the attention word is off; the rest is judged;
- they are not a stop phrase (busy rule), not a dictation command, not a text edit or rewrite phrase, and do not start
  with `spell`;
- at least `EarlyStart.minWords` (4) words;
- the grammar takes neither the words nor the words with a text field focused (`CommandGrammar.match`, so a near
  miss of a command counts as a command), and they name no macro.

Four words is the floor because commands are short and the free-text ones (`type …`, `search for …`, `go to …`) parse
from their lead on, so four words the grammar does not take are not the start of a command in practice. A wrong guess
costs one screen read and a warm-up call that holds nothing of the user.

### Core: `Sources/NoHandsCore/Steering.swift` (new)

- `Steering.Verdict`: `stop`, `append`, `cancelAndAppend`, `queue`.
- `Steering.State { mode: Mode, conversation: Bool }`: `conversation` is a task running in the conversation loop and
  free to take words (not waiting for an answer or paused).
- `Steering.classify(_ transcript: String, state: State, attention: AttentionGate) -> Verdict`:
  - a stop phrase with the busy rule (`attention.isStop(_:busy: true)`) is `stop`, in any state;
  - outside command mode, outside the conversation loop, or not addressed with the attention word on: `queue`;
  - two words or more starting with a negation lead (`no`, `nope`, `not`, `wait`, `don't`, `do not`, `actually no`):
    `cancelAndAppend`;
  - two words or more starting with an addition or correction lead (`also`, `and`, `and also`, `and then`, `then`,
    `instead`, `actually`, `but`, `plus`, `oh and`, `make it`, `make sure`, `the other`, `other one`, `the next`,
    `the previous`, `the first`, `the second`, `the third`, `the last`): `append`;
  - anything else: `queue` (when unsure, as today).
- `Steering.words(_ transcript: String, attention: AttentionGate) -> String`: the words without the attention word.
- `TaskPause.isResume(_ transcript: String, attention: AttentionGate) -> Bool`: `continue`, `go on`, `keep going`,
  `resume`, `carry on`, `go ahead`, `continue the task`, `ok continue`, `okay continue`, `please continue`, `you can
  continue`, normalized like grammar phrases, addressed when the attention word is on.

### Core: `Sources/NoHandsCore/ConversationRequest.swift`

- `ConversationTurns.userWords(_ words: [String]) -> String`: the text block that carries what the user said while
  the task ran, each utterance sanitized and cut like the goal (`IntentStep`'s `goalLimit`, 300), quoted, and marked as
  the user's own words.
- `ConversationTurns.resumed`: the note after a takeover pause ("The user took over the mouse and keyboard, then said
  continue. The screen below is fresh: anything may have changed.").
- `ConversationTurns.first(_:note:)`: the first turn takes a note too (a correction heard before the first reply).
- `ConversationRequestBuilder.warmUpBody() -> Data`: the same model, system prompt (with its cache breakpoint), tool
  list and effort as `body(_:)`, with `max_tokens: 0`, no `stream`, no top-level `cache_control` and no `fallbacks`, and
  one fixed placeholder user message. Per the Messages API's pre-warming rule this runs prefill, writes the cache at
  the system breakpoint (tools then system), bills no output tokens and returns at once. It carries no words and no
  screen.

### Mac: `TaskRunner.swift`, `TaskRunner+Conversation.swift`

- `prepare(mode:)` / `dropPrepared()`: early start. One prepare at a time. Native harness only: a screen read through
  the task's own `observeTimed` (so the observer keeps that walk, NH-200), and the conversation picture when the
  conversation loop will run with screenshots on (kept only when it is an image). With the conversation loop on the
  Claude backend, the warm-up is sent (`ClaudeIntentResolver.warmUp(body:)`), not awaited.
- `run(...)` first awaits a prepare in flight, then takes the prepared state: its first observation asks for the kept
  walk (`reuse: true`), which the observer serves only when the watcher heard nothing in the same app since and the
  walk is at most 5 s old (`NoticeLog.mayReuse`); otherwise it reads again. The prepared picture is used only when the
  first observation equals the prepared one (`Settle.same`) and is at most 5 s old.
- `steer(_ words: String, cancelStep: Bool)`: queues the words for the next turn. With `cancelStep` and a reply
  streaming (or its calls running), the reply is cut off: its calls stop, nothing of it is kept, the calls that ran are
  recorded as a step and named in the next turn, the screen is read again, and the same turn is sent again with the
  words. Without a reply in flight (the screen is settling) the words just go with the next turn.
- `acceptsSteering`: a task runs in the conversation loop, is not cancelled and waits for no answer.
- At each turn boundary (just before a turn is sent) the queued words go into that turn (`userWords`), the row says
  `correction heard`, and the goal the guards read becomes the original goal plus those words, so the shortcut, tab,
  menu-bar, point-click, irreversible and press guards count them exactly as goal words.
- `takeOver() -> Bool`: in the conversation loop, with `takeoverPauseSeconds` above 0 and no answer awaited, it asks
  for a pause (cutting off a reply in flight as above) and returns true; anywhere else (the classic loop, a replayed
  route, a question or a yes being awaited) it cancels the task as today and returns false. At the next turn boundary
  the task pauses: the row says `paused · say continue`, and it waits for an answer of the new kind `.resume`. A resume
  phrase reads the screen again, adds `ConversationTurns.resumed` to the next turn and goes on (`onResume` tells the
  pipeline to watch for a takeover again). Any other words, a stop or the timeout end the task stopped; the row says
  `you took over` unless a stop ended it.
- `act(...)`: before the batch runs, each label target is outlined (`TargetOutlining`, when the overlay offers it).

### Mac: `ClaudeIntentResolver+Conversation.swift`

`warmUp(body:)`: one non-streamed POST with the same key, endpoint and headers as a turn. Skipped with no key, and when a
turn or warm-up went out in the last 4 minutes (the cache is warm). Its usage goes to the session meter. Errors are
logged (status only) and dropped.

### Mac: `OverlayController+Outline.swift` (new)

`TargetOutlining` (`outline(_ frame: CGRect)`), adopted by `OverlayController`: a rounded orange outline around the
element's frame that fades out over 0.6 s by itself.

### Mac: `MergeBuffer.swift`

`set(busy:)`; `transcript` and the early and pause passes check stops with `gate.isStop(_:busy:)`, so a near-miss stop
heard while busy is never merged and is released at once.

### Mac: `VoicePipeline.swift` (and `VoicePipeline+Takeover.swift`, new)

- **Busy state.** `isBusy` is a task running or NoHands' speech playing (or ended under a second ago,
  `SpeakerRule.isSpeaking`). `syncBusy()` hands it to the merge buffer and to a lock the merge window's `emit` reads; it
  runs when a task starts or ends, when NoHands starts a line, and on every partial and transcript.
- **Stop call sites (NH-214's list).** `busy(_:)` uses `isStop(_:busy: true)`; `ownVoiceHeard` uses the busy state;
  `MergeBuffer.transcript`, `earlyTranscript` and `pauseTranscript` use it; the job queue keeps such a stop; the speaker
  gate is asked with `kind: .stop` for it.
- **Stop lane.** When the merge window releases a stop while busy, `emit` also calls `stopReleased(_:trace:)` on the main
  actor at once, outside the job queue: with a task running it stops it (as a stop partial does) and records the stop's
  speech end. The queued stop itself is absorbed when the consumer reaches it, and an utterance spoken before the stop
  that was still waiting (for example on its speaker check) is dropped, as a held job is today. So a stop never waits
  behind another utterance's speaker check.
- **Steering and pausing in `busy(_:)`.** After the stop, a held fixed phrase's yes and the question or confirm answers:
  while the runner waits for `.resume`, a resume phrase resumes it and anything else ends it and is then handled as a
  new request; while `acceptsSteering`, `Steering.classify` decides: `append` and `cancelAndAppend` go to
  `runner.steer`, and the utterance's row says `added to the task`; `queue` holds the job as today.
- **Early start.** `partialHeard` asks `EarlyStart.shouldPrepare` when `earlyStart` is on, no task runs and a runner
  exists, and calls `runner.prepare`. `process` drops the prepared state for every utterance that does not become a model
  task (a command, dictation, an ignored or stale utterance, a macro, a rewrite); `stop()` drops it too.
- **Takeover.** A spoken task (not a macro step) runs under `watchingTask`, which polls `UserTakeoverWatch` like
  `ActionExecutor.watchingForTakeover` does, calls `runner.takeOver()`, and starts a fresh watch when the runner resumes.
  A takeover that ended the task reports `you took over` on the row, as today. Macro steps keep
  `watchingForTakeover`.

### Core: `AppConfig.swift` (two keys, additive)

- `earlyStart` (bool, default `true`): early start on or off.
- `takeoverPauseSeconds` (int, default 60, clamped 0 to 600): how long a taken-over task waits for "continue"; 0 ends it
  at once, as before.

### Docs

`docs/tasks.md` and `docs/using-nohands.md` describe early start, steering and pausing; `docs/privacy.md` says early
start sends nothing new (no words, no screen; the warm-up holds only the fixed instructions and tool list);
`docs/configuration.md` gets the two keys; `docs/voice-commands.md` gets the `continue` row (only while a task is
paused).

## Calls I made

- **The warm-up is a `max_tokens: 0` request with the fixed prefix only.** The `claude-api` skill's pre-warming rule:
  prefill writes the cache at the breakpoint, zero output tokens are billed, the cost is one cache write of the tools and
  system prompt (about 1.25 times their input price), at most once per 4 minutes. It needs `stream` off and must not use
  top-level automatic caching (that would key the cache to the placeholder), so it differs from a turn in those two
  fields and in `max_tokens`; none of them is part of the cached prefix. The screen is never sent early: the warm-up
  carries no words and no screen.
- **A warm-up can go out for an utterance that ends up a command.** It holds nothing of the user, needs four words the
  grammar does not take, and is skipped when the cache is warm. Calling it network use by a command would mean never
  warming, which the ticket asks for.
- **The prepared screen read is the observer's kept walk.** NH-200 already keeps the last native walk and serves it
  only when nothing was notified since in the same app, for at most 5 s. Early start reads through the same observer, so
  "start from the prepared state" is the first observation asking for it. With agent-desktop as the harness, early start
  only warms (a snapshot is not kept).
- **Steering continues the same conversation; a cut-off reply is not kept.** The interrupted reply is never committed
  (its bytes are incomplete); the next turn says which of its calls ran and carries the fresh screen. This keeps the
  conversation append-only and its cache intact.
- **The takeover note is a text note in the next turn, not a tool result.** A reply cut off by the takeover has no
  committed tool calls to answer, and a pause at a turn boundary has results already; the note goes where the nudge and
  the switched-model note go (before the screen).
- **Resume words are a list in Core, matched by the pipeline while the task is paused**, not grammar actions: they mean
  something only to a paused task, and outside a pause "continue" goes where it goes today. The phrase is added to the
  voice command table with that condition.
- **A takeover during a question or a spoken yes ends the task as today.** One answer wait at a time; a pause on top of
  a pending yes would make "continue" a yes.
- **"wait" alone, "no" alone and other one-word replies are queued**, not steering (too unsure). "no no no" stays a stop.
- **The outline covers label targets only** (a point click already gets the click ring), and is not unit tested
  (overlay drawing, `AGENTS.md` § Testing).
- **Files outside the brief's list:** `AppConfig.swift` (two keys, additive) and `docs/voice-commands.md` (one row,
  required by the product rules). `StopFastPath` (partials) already runs only while busy and keeps the exact rule; the
  final utterance applies the near-miss rule.

## Testing

Swift Testing, one table per rule:

- `Tests/NoHandsCoreTests/EarlyStartTests.swift`: partials in, prepare or not out (task requests, short ones, commands,
  near misses, stops, dictation mode, an unaddressed one with the attention word on, an unstable tail).
- `Tests/NoHandsCoreTests/SteeringTests.swift`: utterance and state in; `append`, `cancelAndAppend`, `stop` or `queue`
  out; resume phrases.
- `Tests/NoHandsCoreTests/ConversationRequestTests.swift`: the warm-up body has the turn's system and tools bytes,
  `max_tokens` 0, no stream, no top-level cache control, no words.
- `Tests/NoHandsMacTests/ConversationLoopTests.swift`: a correction spoken during step two changes what step three does;
  a negation cuts off the reply in flight and the same step is asked again with the words; words added mid-task let a
  guard pass that the goal alone refused. Takeover pauses; "continue" resumes with a fresh read and the note; other words
  end the task.
- `Tests/NoHandsMacTests/VoicePipelineTests.swift`: a near-miss stop stops a running task through the pipeline and does
  nothing special when idle; a stop passes while an earlier utterance waits on the speaker check; a prepared state is
  dropped for a command and for dictation and used by a task.
- `Tests/NoHandsCoreTests/AppConfigTests.swift`: the two keys' defaults, values and clamps.

Manual checks (not run here: no microphone, Accessibility, app or model on this machine): early start shortens the time to
the first action on a real task; the warm-up's `cache_creation_input_tokens` and the first turn's
`cache_read_input_tokens`; steering and pausing by voice; the outline is visible and adds no delay.
