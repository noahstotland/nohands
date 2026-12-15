# NH-205: Act on speech sooner: partial transcripts, endpoint by command, instant stop

**Date:** 2026-12-14
**Status:** Shipped
**Shipped:** in PR #211, with differences: [as-built](../as-built/2026-12-14-nh-205-fast-endpoint.md)
**Ticket:** [NH-205](https://github.com/noahstotland/nohands/issues/205)

## Goal

Every command pays for a silence before anything happens, and "stop" waits in the same queues as everything else.
The NH-192 bench put end of speech to action at 1634 ms (p50): endpoint wait 1156 ms, merge hold 501 ms, recognizer
32 ms. This change:

- decodes the growing clip while the user speaks (partial transcripts) and shows it in the HUD,
- decides how long to wait after speech stops from what was said (`EndpointPolicy`): an easy-to-undo complete
  command closes after a short pause (200 ms), clicks and other complete commands keep today's early close, and
  destructive commands, phrases that may go on, dictation and task requests keep the full wait,
- stops a running task or the app's speech from a partial transcript, without going through the utterance or job
  queues,
- replaces the silent `bufferingNewest` drops with queues that never drop a stop and report every other drop.

## What gets built

### Core (pure, unit tested)

1. **`NoHandsCore/EndpointPolicy.swift`**: `EndpointWait` (`short`, `middle`, `long`; `Comparable`) and
   `EndpointPolicy(grammar:attention:macros:)` with `wait(for transcript:mode:frontmost:textFocused:) -> EndpointWait`.
   - **Command mode.** A stop phrase is `short`. With the attention word on, only an addressed phrase is judged (on
     the words after the word); the word alone and unaddressed speech are `long`. A phrase that ends in a dangling
     word or starts with "spell" (`UtteranceMerger.isUnfinished`) is `long`. A phrase the grammar does not parse is
     `long`, except a macro name, which is `middle` (as today). A parsed phrase is `long` when the grammar marks it
     as asking first (`GrammarMatch.confirm`), when any action is destructive, or when it carries words the speaker
     may still be saying (`carriesSpokenText`, `opensRewrite`). It is `short` when every action is easy to undo and
     the phrase is not the start of a longer command. Anything else is `middle`.
   - **Easy to undo** (`EndpointPolicy.isEasyToUndo`): scrolling (`scroll`), moving the pointer by a step or to a
     number (`moveCursor`, not to a named element), showing or hiding numbers and the grid (`showLabels`, `showGrid`,
     `zoomGrid`, `hideOverlay`), and switching mode (`setMode`). Clicks, keys and everything else are not.
   - **Destructive** (`EndpointPolicy.isDestructive`): closing a tab, window or app (`closeTab`, `closeWindow`,
     `closeOtherTabs`, `closeApp`, command-W, command-Q), deleting (the Delete and Forward Delete keys, a delete text
     edit, `clearField`), and locking the screen.
   - **Start of a longer command** (`EndpointPolicy.extends`): a global or front-app pack phrase begins with the
     phrase's words and has more, or the phrase followed by a number ("scroll down" + "five") still parses. Such a
     phrase waits `middle`, so a speaker who pauses before the number is not cut off.
   - **Dictation mode.** Only the dictation commands the grammar already recognizes (`ModeMachine.isDictationCommand`)
     may close early, and they wait `middle`. Everything else, a bare "stop" included (it is typed), is `long`.
   - **Sleep.** Always `long`.
2. **`NoHandsCore/PartialStabilizer.swift`**:
   - `PartialTranscript` (`text`, `stable`, `atPause`).
   - `PartialStabilizer`: `update(_ text:) -> PartialTranscript` keeps the leading words the last two partials agree
     on (compared after `CommandGrammar.normalize`, returned in the newest partial's own words);
     `atPause(_ text:)` returns the whole partial as stable; `reset()` at each new utterance.
   - `StopFastPath.shouldStop(_ partial:, state:, attention:) -> Bool` with `State` (`mode`, `taskRunning`,
     `speaking`): only in command mode while a task runs or the app speaks; the stable words and the whole newest
     partial must both be a stop phrase (`AttentionGate.isStop`), or, at a pause, the whole partial. Never in
     dictation or sleep, never when idle.
   - `PartialCadence`: when the next partial decode is due. The interval is three times the last decode time,
     clamped to 150-250 ms.
3. **`NoHandsCore/PauseTracker.swift`**: `PauseTracker` measures the trailing quiet at 16 ms resolution from frame
   energy: quiet is below `max(3 × noise floor, 0.002)`, where the floor is the quietest frame of the last 1.5 s.
   `trailingQuietMs` is the quiet run at the end of the audio fed so far; `usable` is false when the floor is too
   close to the speech peak (threshold above a quarter of the peak), so in loud noise the short pause never fires and
   the VAD's own waits decide. `reset()` at each closed utterance.
4. **`NoHandsCore/BoundedQueue.swift`**: `BoundedQueue<Element>` with `push(_:_ class:) -> [Element]` (what it
   dropped) and `popFirst()`. Classes: `keep` (a stop: never dropped), `normal` (dropped oldest first when the queue
   is over capacity, after any `latest`), `latest` (a partial: replaces the queued one, silently). When only `keep`
   items are queued the queue grows past capacity rather than drop one.
5. **`AppConfig`**: `partialTranscripts` (Bool, default `true`) turns partial transcripts, the short pause and the
   stop fast path off, back to today's endpointing; `shortPauseMs` (Int, default 200; 0 turns the short pause off).
   `EarlyCloseLedger.audio(forEarly:)` and `audio(forFull:)` count voice after a close only from the next 4096-sample
   chunk boundary on, since a short-pause close can fall inside a chunk the VAD already called voiced.

### Mac

6. **`NoHandsMac/PartialTranscripts.swift`**: `SpeechFrontEnd`, the audio stage shared by `VoicePipeline` and
   `EndpointReplay` (so the bench measures the live path): takes 1024-sample pieces (64 ms), feeds `PauseTracker`
   each piece and the VAD each full 4096-sample chunk, runs the assembler as today, and yields `ASRJob`s:
   `full` and `early` as today, `partial` while speech is active (when `PartialCadence` says it is due, command and
   dictation mode, not sleep) and `pause` once per quiet run when the trailing quiet reaches `shortPauseMs` (command
   mode only). The clip is the assembler's open segment plus the pieces not yet in a VAD chunk.
   `PipelineQueue<Element>`: an `AsyncSequence` over `BoundedQueue` behind a lock, for the ASR jobs and the job
   queue.
7. **`VoicePipeline`**:
   - `ASRJob.Kind` gains `partial` and `pause`. `runASR` decodes them with the loaded model (no second model), runs
     the text through the vocabulary, updates the stabilizer, calls `onPartial` and `MergeBuffer.partial`. A `pause`
     job asks `MergeBuffer.pauseTranscript`, which releases a `short` transcript at once (no merge hold) and records
     the early close in the ledger. The `early` job (the VAD's early silence) is accepted at `middle` or `short`.
   - `start` uses `MicrophoneCapture(chunkSize: 1024)` when partials are on, `SpeechFrontEnd`, and two
     `PipelineQueue`s: ASR jobs (full jobs `keep`, early and pause `normal`, partials `latest`; capacity 4) and
     transcripts (stop `keep`, anything else `normal`; capacity 4). A dropped transcript is shown on its own row
     as "dropped (busy)", logged and written to the command log as ignored.
   - `partialHeard(_:)` on the main actor: `StopFastPath` with the live state (`activeTask`, the speaker's current
     line); a hit runs the same stop as `busy()` (cancel the runner and task, drop the held job, cut the speech)
     on the listening row, and the later full "stop" utterance is absorbed instead of shown twice.
   - The HUD shows the partial on the listening row; a row opened by a partial is cleared if the speech is
     abandoned.
8. **`MergeBuffer`**: takes a `wait: @Sendable (String, Mode) -> EndpointWait` closure (the policy) in place of
   its early rule. `earlyTranscript` accepts `wait <= .middle` (a stop always in command mode), `pauseTranscript`
   accepts `short` (and a stop), both only with nothing pending. `wantsEarlyPass` is true in command and dictation
   mode (dictation commands may close at `middle`). `partial(_:)` shows the pending words plus the partial.
9. **`MicrophoneCapture`**: `init(echoCancellation:chunkSize:)`, default 4096 (the CLI tools keep it).
10. **`EndpointReplay`** runs on `SpeechFrontEnd` with 1024-sample pieces, records a `pause` close like an early one,
    and reports `fastStopMs`: when a stop partial would have stopped a running task, from the true end of speech.

### CLI

11. **`speech-bench --partials on|off`** (default: the config's `partialTranscripts`), printed in the header, and a
    `fast stop (task running)` p50/p95 line for stop files.

### Docs

`docs/configuration.md` (two keys), `docs/using-nohands.md` (what closes when, the instant stop, the HUD partial),
`docs/cli.md` (the flag).

## Calls I made

- **Re-decode with the loaded Parakeet model, not a FluidAudio streaming manager.** The bench measured the batch
  recognizer at a real-time factor of 0.015 (32 ms per utterance), so decoding the growing clip every 150-250 ms
  costs little and the partial has the final model's accuracy. `StreamingEouAsrManager` uses the Parakeet EOU 120M
  model (FluidAudio documents 5.7-9% WER on LibriSpeech, against about 2% for the batch TDT models) and
  `StreamingUnifiedAsrManager` uses a separate Unified 0.6B encoder per latency tier (320 ms tier: RTFx 10,
  slower than re-decoding). Both need a new model download, and this machine runs other agents' builds, so I did not
  download and benchmark them; the comparison above is from FluidAudio's own published numbers in
  `.build/checkouts/FluidAudio`. With no streaming model there is nothing to fall back from: the "falls back to the
  batch path and says so once" item has no case.
- **The short pause is measured from frame energy at 64 ms steps, not by the VAD.** Silero in FluidAudio needs
  4096-sample (256 ms) chunks, so 200 ms and 350 ms both round to one chunk. `PauseTracker` gates on an adaptive noise
  floor and turns itself off in loud noise, where the VAD tiers decide as today. The pause only triggers a decode;
  releasing still needs the policy to say `short` for the whole partial.
- **The microphone delivers 1024-sample pieces to the pipeline** (the VAD still gets 4096). The CLI's recorder and
  `listen` keep 4096.
- **Three tiers.** `short` = `shortPauseMs`, `middle` = today's early close at `earlySilenceMs`, `long` = `silenceMs`
  plus the merge window. Clicks (by number) keep `middle` as the brief asks; a click by name keeps `long`, as today
  (the name may go on).
- **Destructive commands and confirm phrases move from `middle` to `long`** ("close tab", "quit app", "press
  delete", "empty trash"). They used to close early. That costs them about a second, on purpose.
- **"Start of a longer command" is a table and number check**, not a full grammar enumeration: a pack or global
  phrase that extends the words, or the words plus "five" still parsing. "scroll down" therefore waits `middle`;
  "scroll down five" is `short`.
- **Dictation commands close at `middle`, never `short`**: a 200 ms pause in a sentence that starts "command mode"
  must not switch modes and send the rest of the sentence to the model.
- **Stop fast path needs agreement**: the stable words and the newest partial both a stop (or the whole partial at
  a pause). "stop the music" never stops a task from a partial; the normal path handles it as today.
- **The status row for a drop is the utterance's own row on the board** ("dropped (busy)") plus the log and the
  command log. The menu-bar status line belongs to `AppDelegate`, outside this ticket's files.
- **`partialTranscripts: false` turns off partials, the short pause and the fast stop**, and keeps the policy's
  `middle`/`long` split and the new queues. The bench's `--partials off` runs that path on the same build.
- **NH-191 (PR #202) is not merged yet.** The policy calls `CommandGrammar.match` and `StopWords` through
  `AttentionGate`, so its canonical forms and new stop phrases apply without code here once it lands. I merge
  `origin/main` before the PR and before the final report.

## Testing

Table tests, one per rule (`AGENTS.md` § Testing):

- `EndpointPolicyTests`: partial transcript, mode (and attention word) → expected wait.
- `PartialStabilizerTests`: the stabilizer on partial sequences; the stop fast path: which partials stop in which
  state, including dictation text that contains "stop"; the cadence clamp.
- `PauseTrackerTests`: quiet run and usability on synthetic frames (silence, speech, noise at two levels).
- `BoundedQueueTests`: a stop survives a full queue; normal drops are reported oldest first; partials coalesce.
- `AppConfigTests`: the two keys' defaults and parsing.
- `ASRLoopTests`: a `pause` job releases a `short` command and not a `middle` one; partials reach `onPartial` and
  release nothing.
- `MergeBufferTests`: the early-rule table moves to the policy (destructive and confirm rows added).
- `VoicePipelineTests`: a stop partial cancels a running task without a job in the queue.

Manual (not run here: needs the microphone and a running app): speak "show numbers" and see it act after a short
pause; say "stop" during a task and see it stop as the word ends; watch the HUD grow while speaking.

Bench: `scripts/make-speech-corpus.sh`, then `speech-bench` on `main` and on this branch, same corpus; both tables
in the PR and the as-built note.
