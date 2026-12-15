# NH-206: Run a task as one conversation with tools, screenshots and streaming: Design

**Date:** 2026-12-14  **Ticket:** [NH-206](https://github.com/noahstotland/nohands/issues/206)
**Status:** Shipped
**Shipped:** in PR #209, with differences: [as-built](../as-built/2026-12-14-nh-206-conversation-loop.md)

## Goal

A multi-step task today is a chain of unconnected structured-output requests: each step rebuilds the whole prompt, gets one small batch back, waits for the full reply, and remembers earlier steps only through History lines. This adds a second task loop for the Claude backend that runs the task as one growing conversation with tools: the cached prefix is reused on every step, several actions come back per turn, each starts as soon as its tool call is complete, and every tool result carries the fresh screen with a downscaled picture of the focused window.

## Non-goals

- The classic loop's behavior does not change. Its guard-and-execute block moves into a shared method that both loops call; nothing else in it is rewritten, and `settle` (NH-200) is not touched.
- The default model does not change; `intentModel` and `intentEffort` drive both loops.
- Out of scope: starting a task before the user stops speaking, steering a running task by voice, replaying routes without the model.
- Failure would mean: a tool call runs without passing the decoder and every guard; a partial tool input runs; a spoken stop or takeover does not end the stream; a picture is taken while secure input is on or a password field has focus; an earlier turn of the conversation is changed.

## What gets built

### Loop choice (Core)

- New `TaskLoop` (`auto`, `conversation`, `classic`) and `LoopChooser.useConversation(loop:backend:hasTransport:rejections:)` in `Sources/NoHandsCore/LoopChooser.swift`. The conversation loop runs when the loop is `auto` or `conversation`, the effective backend is Claude, the resolver offers a conversation transport, and fewer than `LoopChooser.maxRejections` (2) malformed-request rejections happened this session. The local backend and `classic` always get the classic loop.
- `ConversationFallback.classify(status:body:hadPicture:)` sorts a failed turn: 429 and 5xx are transient (the NH-194 `RetryPolicy` applies), a 400 or 413 about an image or size with a picture in the pending turn is sent again once without the picture, a size problem without one falls back without counting, any other 400 is malformed (falls back and counts toward the session's two), and anything else ends the task as the classic loop would (`PipelineText.hud`).

### Tools and system prompt (Core)

- `Sources/NoHandsCore/ConversationTools.swift`:
  - `ConversationTools.definitions`: four tools, fixed for every task so they cache across tasks:
    - `act`: one action. Its input schema is the existing flat action object from `IntentSchema.orderedSchema` (every kind, `kind` required, other fields optional), plus an optional `expect` object.
    - `done` (`summary`), `stuck` (`reason`), `ask_user` (`question`).
    - Each tool sets `eager_input_streaming: true`. No `strict` and no forced `tool_choice` (current models reject forced tool use).
  - `ConversationPrompt.system(for: HarnessKind)`: a conversation preamble (how turns, tools, expectations and pictures work; how the classic status words map to tools; which text is the user's), then the classic prompt's transcript paragraph, action catalog, media and route guidance, and Rules, cut from `IntentSchema.systemPrompt` at fixed markers (no copy that can drift), then `tabKindsRule`, the harness rules under agent-desktop, and picture rules. One string per harness, fixed for the task.
- `ConversationCall.decode(name:input:)`: a tool call becomes `.act(Action, ExpectedOutcome?)`, `.done`, `.stuck`, `.ask` or `.rejected(reason)`. The action goes through the existing `IntentDecoder` action reader (its `action(from:)` loses `private`). Input that is not a JSON object, an unknown tool, an unreadable action, a bad `expect` or a blank question is rejected with a reason written by code.

### Expected outcome (Core)

- `Sources/NoHandsCore/ExpectedOutcome.swift`: `ExpectedOutcome` with optional `window_title`, `url`, `element` and `focused_value`, each a case-insensitive "contains". `decode` rejects unknown keys and non-strings; all blank means no check. `check(_ observation:)` returns `.met`, `.missed(reason)` or `.unchecked(reason)` (the native harness marks no focused element, so `focused_value` is unchecked there; unchecked does not stop the batch).

### Requests (Core)

- `Sources/NoHandsCore/ConversationRequest.swift`:
  - `Conversation`: the committed messages (serialized, append-only; no API edits an earlier one) and one pending user turn. `commit()` moves the pending turn in once a reply streamed; only the pending turn can be rebuilt (the picture drop).
  - `ConversationRequestBuilder(model:effort:harness:)`. `body(_:)` is `model`, `max_tokens` 8192, `stream: true`, `fallbacks: "default"` (as the classic body), top-level `cache_control` (automatic caching for the growing tail), `system` with one explicit `cache_control` breakpoint (the fixed prefix: tools render first, so tools and system cache together), `tools`, `output_config.effort`, `messages`. No `thinking` field (the model default). Headers are the classic ones.
  - `ConversationTurns.first(_ request: StepRequest)`: the classic user message (`ClaudeRequestBuilder.userBlocks`: earlier task, goal, site routes and pack playbooks, saved route, the screen, `Request:`) and the picture.
  - `ConversationTurns.results(_ results: [ToolResult], request:)`: one `tool_result` per call in order (`is_error` on a failed or rejected one), then the fresh screen as text (the classic observation block, `Step n of m` first) and the picture. The user's answer to `ask_user` is written only by code, after `User answered:`.
  - `ConversationTurns.nudge`: the user turn after a reply with no tool calls.
- Cache cost: the prefix is reused on every turn; each request writes only what the last turn added. Screenshots are never dropped: at about 900 visual tokens each (1024 px long side) the 30-step maximum stays under 30k tokens of cached reads, and dropping old pictures would rewrite earlier turns and lose the cache from that turn on.

### Streamed replies (Core)

- `Sources/NoHandsCore/ConversationStream.swift`: `ConversationStream.feed(_ line:)` reads the server-sent event lines (`data:` lines only) and returns `StreamEvent`s:
  - `.call(ToolCall)`: a tool call whose block has ended. A call is released only when the next block starts or the reply ends with `tool_use` or `end_turn`. A block that is the last one before `max_tokens` or `refusal` is never released: its input may be cut off.
  - `.end(TurnEnd)`: stop reason, the assistant content to send back (text, thinking with its signature, redacted thinking and tool use blocks, in order and unchanged; an input that is not valid JSON is sent back as `{}` and its call is answered with an `INVALID_JSON` error), every call, the reply's text, and usage (cache reads and writes included).
  - `.failed(kind)`: an `error` event in the stream (overloaded, rate limit, API error).

### Streaming transport (Mac)

- `IntentHTTP.lines(_:session:)`: the response head (status, `retry-after`), then lines, refusing redirects like `send`. A non-2xx ends with `IntentError.http` and the start of the body. Errors map as `send` maps them.
- `ConversationTransport` (protocol, next to `IntentResolving`): `turn(body:)` streams one turn's lines; `record(_:)` counts its usage. `IntentResolving.conversation` (default nil) hands it over; `ClaudeIntentResolver` returns itself, so usage reaches `takeUsage` and the session meter like any call. The request's idle timeout is `llmDeadlineMs`: no line for that long is a timeout.

### The loop (Mac)

- `TaskRunner.run` asks `LoopChooser` after the first observation and the route match, before the plan. The conversation runs in `Sources/NoHandsMac/TaskRunner+Conversation.swift` (`runConversation`) and returns either an outcome or a fallback with the steps used and the current screen; the classic loop then continues from that screen and step, with History holding what the conversation did.
- One turn is one step. For each released call, in order:
  - decode (`ConversationCall`), `TypedAddressGuard`, then the shared `act(...)` method, which is the classic loop's guard-and-execute block moved out: name binding, picture point mapping and window recheck, `ShortcutGuard`, `TabGuard`, `MenuBarGuard`, the `IrreversibleGuard` spoken yes, `PressGuard`, the executor, the overlay reset. A rejected call runs nothing.
  - a point is valid only in the turn's first call (the picture predates the batch).
  - a call with `expect` settles and checks the fresh screen.
  - the first rejected call, failed action or missed expectation stops the batch: the calls after it are answered "not run".
- A stop or takeover cancels the stream: `cancel()` cancels the in-flight task, and `runCancellable` now restores the outer task when a nested one ends, so the stream's task stays cancellable while an action runs.
- After the reply ends: the turn is recorded in History (intent: the reply's text, else the actions; targets named as in NH-194), repeat and alternation detection run on the batch, the screen settles, and the results turn is built.
- Retries: a transient failure before anything of the turn ran is sent again under `RetryPolicy`. A broken stream after an action ran falls back to the classic loop from the current screen (the turn cannot be asked again without repeating actions).
- Timing and tokens: each step logs `task: step n` with `StepTiming` (model time is the stream's wait, actions excluded) and `claude: turn n` with the time to the first action and `ClaudeUsage.logFragment` (cache reads and writes).

### Parity with the classic loop

| Capability | Conversation loop |
|---|---|
| Questions to the user | `ask_user`: same row, spoken prompt, answer wait and timeout; the answer goes back in the tool result after `User answered:` |
| Actions that ask first | the same `IrreversibleGuard` wait inside the shared `act` method |
| Reading tools (clipboard, field values, page, notifications) | the same executor readings, shown under `Read:` in the next screen |
| Done rule (NH-194) | `done` alone is accepted; `done` after actions is confirmed on the next screen. In the confirming turn act calls are held until the reply ends, so actions that repeat the claimed ones on the same targets are not run twice |
| Media goals | the same "not playing yet" check after `done`, once, then stuck |
| Follow-ups | the earlier task in the first message; `lastTask` from the turn records |
| Route memory hints and saving | the saved route in the first message; a route is saved from the turn records under the same rule |
| Pack and site playbooks | in the first message (`SitePlaybooks`) |
| Step cap, media step cap | one turn per step; one confirming turn past the cap |
| Stop, takeover | cancel the stream and any running action |
| Bad replies | a turn with no usable call, or a reply with no tool calls, counts; two in a row fail the task as today |
| agent-desktop harness | harness system prompt and kinds, fixed for the task |
| Browser tabs | the same tab ledger and `Tabs:` list |
| Plans (`PlanEngine`) | not used: batches replace them |
| Vision fallback (`visionFallback`, `look`) | not needed: every tool result has a picture; `look` runs as a no-op |
| Local backend | classic loop |

Nothing in the table is left out, so the chooser sends a task to the classic loop only for the backend, the `taskLoop` key, a missing transport, or two malformed-request rejections this session.

### Screenshots (Mac and Core)

- `ScreenshotProviding.capture(badges:maxSide:)` (default forwards to `capture(badges:)`) and `secureInputActive()` (default false). `WindowScreenshotter` downscales to `maxSide` (1024 for the conversation, 1200 as before for the vision fallback) and refuses to capture while `IsSecureEventInputEnabled()`.
- `ConversationPicture.withheld(observation:secureInput:)` (Core): secure input, a focused secure text field, or an open menu or sheet means no picture; the screen says why (`Screenshot: unavailable (…)`).
- `TaskRunner` keeps a second provider for the conversation: the one it is given, or a `WindowScreenshotter` on the executor's element provider, when `taskScreenshots` is on. Coordinates map back with `ScreenshotGeometry`.

### Config, menu, docs

- `AppConfig`: `taskLoop` (default `auto`, unknown values `auto`) and `taskScreenshots` (default `true`, lenient). `conversationScreenshotsEnabled` is true when the key is on, the backend is Claude and the loop is not `classic`.
- `AppDelegate`: one menu line, `Task screenshots: on` or `off` (with the backend on Claude), and the Screen Recording item also shows when conversation screenshots are on and not granted.
- `docs/privacy.md` (the screenshots entry starts with what is now sent), `docs/tasks.md` (the conversation loop), `docs/configuration.md` (two keys).

## Calls I made

- **Screenshots are on by default for the conversation loop.** The ticket asks for it. This changes a documented default: with the Claude backend each task step now sends a picture of the focused window. It is called out in the PR's release note and at the top of the privacy entry, with `taskScreenshots` `false` to turn it off.
- **One `act` tool with the existing flat action shape**, not one tool per kind (45 tools) or per schema branch. The classic prompt's action catalog then applies unchanged, and each tool call is one action, so a batch is several calls.
- **No `strict` tool schemas.** The flat action object has more optional fields than strict mode documents, eager input streaming turns off server validation anyway, and the decoder validates every input. A schema rejection is an error tool result.
- **Automatic caching for the tail plus one explicit breakpoint on the system block**, instead of moving explicit markers: no earlier turn's bytes ever change, and the four-breakpoint limit never forces removing one. No screenshot dropping (see Requests).
- **A tool call is released at the start of the next block or at the end of the reply**, not at its own `content_block_stop`: a block that was cut off at `max_tokens` also gets a stop event. Earlier calls in a reply that is later refused have already run; only the last one is held.
- **In a confirming turn act calls wait for the end of the reply**, to keep NH-194's "repeated claimed actions are not run twice".
- **Repeat detection runs after the batch** (its calls start before the batch is known), so the third identical batch runs before the task ends stuck.
- **The thinking setting is left at the model default** (no `thinking` field, as the classic body); thinking blocks are sent back unchanged with their signatures.
- **`max_tokens` 8192** for a streamed turn (the classic step uses 2048, then 4096).
- **The screen and picture go after the tool results** in the same user message, not inside one result, since they belong to the whole batch.
- **The session's two-rejection count lives in a shared `ConversationLedger`** so a backend switch, which builds a new runner, does not reset it; tests inject their own.
- **Expectations cover window title, URL, an element's name and the focused field's value**; `focused_value` is unchecked on the native harness.
- **`TaskRunner` members the new file needs lose `private`** (Swift's `private` is file-scoped); no behavior changes.

## Testing

- Core, one table per rule:
  - `ConversationRequestTests`: cache markers (one on system, top-level automatic, none in messages), the tool list (names, `eager_input_streaming`, no `strict`), append-only (every committed body is a prefix of the next), the picture in the first and results turns, the answer marker written only by code.
  - `ConversationStreamTests`: recorded event streams written from the documented wire format: a text and two tool calls, thinking with a signature, a partial input split over deltas, malformed JSON, a call cut off at `max_tokens`, a refusal, an `error` event, usage.
  - `ConversationCallTests`: decoding and rejection of tool calls (unknown tool, bad action, bad `expect`, blank question) and `ExpectedOutcome.check`.
  - `LoopChooserTests`: the chooser and `ConversationFallback.classify`.
  - `AppConfigTests`: rows for the two keys.
- Mac (`ConversationLoopTests`, fake transport and fake screen):
  - a three-step task completes in one conversation (three requests, each the previous one plus a turn);
  - a call the shortcut guard blocks does not run and the calls after it are answered "not run";
  - a malformed-request 400 finishes the task in the classic loop, and two in a session keep later tasks on the classic loop;
  - a stop during the stream ends the task stopped.
- Not unit tests (manual checks, listed in the PR): a live Claude run, the picture of a real window, secure input, the menu line.
