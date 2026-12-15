# NH-194: Make the task loop remember its actions, verify done and survive errors: Design

**Date:** 2026-12-14  **Ticket:** [NH-194](https://github.com/noahstotland/nohands/issues/194)
**Status:** Shipped
**Shipped:** in PR #199, with differences: [as-built](../as-built/2026-12-14-nh-194-task-loop-repair.md)

## Goal

Four gaps in the task loop:

- History tells the model only the kinds of its past actions (`[click]`), so it does not know what it clicked and repeats itself.
- `done` ends the task on the model's word, and the route is saved on that word too.
- The decoder silently drops actions it cannot read (`compactMap`) and treats a missing `status` as `done`. A reply cut off at `max_tokens` fails to parse and ends the task.
- Any network error (timeout, 429, 529, 5xx, connection reset) ends the task. Nothing is retried.

Also: a loop that alternates two batches (A, B, A, B) runs to the step cap, and nothing records where a step's time went.

## Non-goals

- The step schema and the system prompt's rules stay as they are. New guidance goes in the user message, like today's "Steps 2 and 3 ran the same actions" note.
- Out of scope: screenshots, streaming, prompt caching, `ScreenObserver`, `AXQuery`, `ActionExecutor`.
- Failure would mean: typed or searched text shows up in History; a reply with an unreadable action runs part of its actions; a retry wait outlives a spoken "stop"; a route is saved from a `done` nobody checked.

## What gets built

### History lines name the target (Core)

- New `TargetName` (title, role) and `ActionSummary.described(_:targets:)` in `Sources/NoHandsCore/ActionSummary+History.swift`. Each action is written with its schema kind and its target:
  - label clicks: `click "Reload" button`
  - named elements: `set_value "Search"` (with the text's length)
  - key chords: `press_key command+l`
  - URLs by host: `open_url youtube.com`
  - apps: `open_app "Safari"`
  - menu paths: `menu_item "File > New Tab"`
  - surfaces: `click_in menubar "Wi-Fi"`
  - points and grid cells: `click at 120,40`, `click number 5`
  - typed, searched, set and clipboard text appears as its length only: `type_text (12 chars)`.

  Names are cut to 40 characters, and pass through the builder's `sanitize` and `unmarked` like the rest of History. This text holds element names and goes only to the intent backend, never to a public log. `ActionSummary.kinds` stays as the payload-free summary.
- `StepRecord` (`IntentStep.swift`, an additive edit outside the owned list) gains three fields:
  - `targets: [Int: TargetName]`: the title and role of each label the step used, on that step's screen.
  - `screenChanged: Bool?`: whether the screen after the settle differs from the one the step acted on (`Settle.same`). Nil when no settle ran.
  - `claimedDone: Bool`.
- `ClaudeRequestBuilder.historyLine` writes `  3. <intent> -> [click "Reload" button, type_text (5 chars)] (ok, screen changed)`. A failed step reads `(FAILED: <reason>, screen unchanged)`. The Ollama path shares the builder, so it gets the same lines.
- Two new notes after History, built the same way as the repeat note:
  - after A, B, A: `Steps 1 to 3 alternate between two sets of actions. Try a different approach now; repeating the pattern ends the task.`
  - after a claimed `done` (the confirm request): `Step n said done. Check the screen below: if the goal is met, answer done with no actions; if not, continue.`

### Bad replies are not run (Core decoder, Mac resolver)

- `IntentDecoder.step(fromPayloadText:)` is strict. A missing or unknown `status` throws `IntentDecodeError.rejected(intent:reason:)` with reason `no valid status`. Any action that does not decode throws `rejected` with `action N ("kind") could not be read`. The kind is cut to letters and underscores, 30 characters at most. Nothing from the reply runs.
- `IntentDecoder.actions(fromPayloadText:)`, which reads the intent fixtures' `accept` entries (they carry no status), still allows a missing status. Every action must still decode.
- `stop_reason: "max_tokens"` (Claude) or `done_reason: "length"` (Ollama) throws `IntentDecodeError.truncated` before the text is parsed.
- `ClaudeIntentResolver.resolve` retries a truncated reply once with `max_tokens` 4096 (normally 2048). Both calls are counted in usage.
- `TaskRunner` handles a `rejected` or `truncated` reply that reaches it like this:
  - It records a failed step: `StepRecord(intent:, actions: [], failure: "reply not run: <reason>")`, plus a failed trail row.
  - It asks again on the same screen, using the next step number.
  - A second bad reply in a row ends the task `failed` with today's decode HUD (`didn't catch that`).

### Transient failures are retried (Core policy, Mac loop)

- New `RetryPolicy` in `Sources/NoHandsCore/TaskLoopRules.swift`:
  - **What is transient:** `timeout`, `connection` and HTTP 429, 500 to 599 (529 included). Any other 4xx is permanent, and so are decode, no key, local model missing and not running, and cancel.
  - **Delay:** 500 ms, then 1 s, capped at 4 s. Equal jitter: the delay times 0.5 + 0.5 × jitter.
  - **Retry-after:** honored as the minimum delay (`retryAfter(_:)` parses whole or decimal seconds; an HTTP date counts as absent).
  - **Limit:** at most 2 retries. A retry never starts if it could end past 2.5 × the call deadline from the step's first call: elapsed + delay + deadline > budget means give up.
- `IntentResolving.takeRetryAfter()` defaults to nil. `ClaudeIntentResolver` keeps the `retry-after` header of its last non-2xx response and returns it once.
- `TaskRunner.resolveCancellable(_:step:)` loops on that policy:
  - The deadline is `llmDeadlineMs`, or `localLlmDeadlineMs` on the local backend.
  - Jitter comes from an injected `random`.
  - The wait goes through the injected `sleep` inside `runCancellable`, so `cancel()` ends it at once.
  - The row shows `step n · model busy, trying again`, and the log gets `task: step n retry k after <ms>ms (<class>)`.
  - Once retries are exhausted, the task fails with today's HUD for that error.

### Done is confirmed (Core rule, Mac loop)

- `DoneCheck.verdict(actions:confirmEnabled:)` in `TaskLoopRules.swift`:
  - `done` with no actions: accept, and a route may be saved.
  - `done` with actions and the check on: confirm.
  - `done` with actions and the check off: accept, but save no route.
- New config key `confirmDone` (`AppConfig.swift`, an additive edit outside the owned list), on by default. A value that is not a bool keeps the default.
- When `TaskRunner` gets a confirm verdict:
  1. It runs the actions and records the step with `claimedDone`.
  2. It waits for the screen to settle.
  3. It asks once more (the next step) with the fresh screen and the note above.
- What happens next depends on the reply:
  - `done` with no actions: confirmed. The finish line uses the claimed step's intent and readings.
  - `done` with the same actions as the claimed step, aimed at labels that still have the same title and role: also confirmed, and the actions are not run a second time (they may have sent a message).
  - Anything else: it is handled as an ordinary step, so the claim is refuted and the task goes on.
- A claim on the last step still gets its confirm call. On that extra call, anything but `done` with no actions ends `stuck: step limit reached`.
- The media check (playback goals) still applies after an accepted `done`.
- `saveRoute` runs only when the accepted `done` allows a route (`routeAllowed`).

### Loops

- `RepeatDetector.record` returns `Loop?`:
  - `.same`: `limit` identical batches in a row (as today).
  - `.alternating`: the last four non-empty batches are A, B, A, B with A ≠ B.

  An empty batch still resets the detector. The runner ends `.same` with `repeating the same action` (unchanged) and `.alternating` with `going back and forth between two actions`.

### Timing

- `StepTiming` (observe, model, act and settle, in ms) in `TaskTrail.swift`, with `line` = `observe=120ms model=900ms act=40ms settle=300ms`. Its parts:
  - `settle`: the wait before the step, today's `settleTimes`.
  - `observe`: the part of that wait spent reading the screen.
  - `model`: the resolve, retries included (0 for a planned step).
  - `act`: the executor.
- `TaskRunner.stepTimings` keeps them for the run. Each executed step logs `task: step n <line>` through `PipelineLog.info`: numbers only, so the line is public. That is the task log in the unified log, and `nohands-cli task` prints it in a terminal (PipelineLog mirrors to a tty).

## Calls I made

1. History shows a URL by host only (the ticket says "the site of a URL"), and a label click by title and role, not by number (numbers change between screens).
2. A malformed payload (not `{"actions": [...]}`) still fails the task as today. Only status and action problems, and truncation, count as a bad reply that is asked again. A refusal still fails.
3. A bad reply uses a step number, so the step cap bounds it, and two in a row end the task. That way a model that keeps sending junk costs two calls, not twelve.
4. Retry budget: at most 2 retries, inside 2.5 × the call deadline (30 s for Claude's default 12 s), so one timeout can be retried once. A retry-after that does not fit fails the task now rather than waiting.
5. Retries live in `TaskRunner`, not the resolver, so both backends get them and the injected sleep makes the stop test deterministic. Retry-after reaches the runner through `takeRetryAfter()`, like `takeUsage()`, because adding an `IntentError` case would break the exhaustive switch in `PipelineText`, which this ticket does not own.
6. The confirm request is the next step, not a hidden call: it shows on the trail, counts against the cap (one extra call is allowed at the cap), and its `done` with no actions is the confirmation.
7. With `confirmDone` off, a `done` with actions is accepted unconfirmed and saves no route. A `done` with no actions (including a plan's finish) counts as confirmed, because the model has already seen the screen after the last actions.
8. Alternation is caught at A, B, A, B (four batches) to match the three-batch repeat limit, with a warning note after A, B, A.
9. "Screen changed" uses `Settle.same`, so a ticking clock counts as a change. That errs toward telling the model something happened.
10. Timing is logged by `TaskRunner` through `PipelineLog`. `nohands-cli task` shows it in a terminal without a change to `main.swift`.
11. Outside the owned files, three small additive edits: `StepRecord` fields (`IntentStep.swift`), the `confirmDone` key (`AppConfig.swift`), and its row in `docs/configuration.md`.

## Testing

- Core table tests:
  - `ActionSummary.described`: one row per target kind, and typed text never appears.
  - `historyLine` content: screen changed or not, failure, and the alternation and confirm notes.
  - Decoder: unreadable action, missing or unknown status, truncation for Claude and Ollama, and fixtures still allowed without a status.
  - `RetryPolicy`: each error class, retry-after, the budget, the retry cap, jitter bounds.
  - `DoneCheck`, and `RepeatDetector` (same and alternating).
- `TaskRunnerTests` with the fake resolver:
  - an undecodable reply is not run and is asked again
  - two in a row fail
  - each retried error class, and the retry budget
  - a 400 is not retried
  - a stop during a retry wait ends the task within one scheduling turn (injected sleep)
  - confirmed and refuted `done`, the cap extra call, route saved only after a confirmed `done`
  - the alternating loop
  - per-step timing recorded
- `ClaudeIntentResolverTests` with the HTTP stub: a truncated reply is asked again with 4096 tokens, and `retry-after` is reported.
- Not runnable here: anything against a real model, and the intent fixtures (`nohands-cli eval`), which need a key.
