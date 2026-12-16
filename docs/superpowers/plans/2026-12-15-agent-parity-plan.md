# Agent parity plan: a voice assistant on Claude and on the local model

**Date:** 2026-12-15
**Status:** The local path (milestones 1 and 2) is built; every item through wave 5 merged except M1 and A5, and L5 was a no-go. Milestone 3 (M1, A5, M3) waits on a Claude key and a ChatGPT Pro seat. As-built: [2026-12-16-nh-368-agent-parity.md](../as-built/2026-12-16-nh-368-agent-parity.md). The rest of this file is the plan as written on 2026-12-15; tickets and PRs are mapped in section 11.
**Owner of decisions:** Noah Stotland
**Audience:** the developers and agents who will build it. Read `AGENTS.md` and `docs/agents/project.md` first; every rule there applies to every item here.

## 1. Goal

NoHands should act as an assistant, not a command interpreter. The reference request is:

> "open messages and reply to emily that I am disappointed with her approach"

The app must find Emily, read the recent conversation, write a reply in the user's voice (to Emily: "your approach", not "her approach"), show the draft, and send it.

Two targets, in priority order (Noah, 2026-12-15: the local model is the main focus):

1. **Local backend, first.** The reference request, the skill requests in section 4 and short tasks in any app (L8) work with no network. Open-ended control of arbitrary apps is not promised locally (section 9); L5 is a time-boxed test of whether a local vision model changes that.
2. **Claude backend, second.** With a key, at least as good as OpenAI's Skydive (<https://openai.com/index/meet-skydive/>) on a head-to-head task sheet run on the same Mac (item M3). It builds on the same skills, compose rule and draft card, so the local work is not thrown away.

## 2. Where the code is today

Measured or read on 2026-12-15 at `8e773b7`.

| Fact | Source |
|---|---|
| A request the grammar does not match runs as a task: observe, ask the model, act, repeat | `docs/tasks.md`, `Sources/NoHandsMac/TaskRunner.swift` |
| On Claude a task is one streamed conversation with four tools (`act`, `done`, `stuck`, `ask_user`) | `Sources/NoHandsMac/TaskRunner+Conversation.swift`, `Sources/NoHandsCore/ConversationTools.swift` |
| The Claude system prompt is cut out of the small-model prompt at string markers | `ConversationPrompt.slice`, `ConversationTools.swift:109` |
| The prompt asks for literal typing and the fewest actions; a question is status `ignore` | `Sources/NoHandsCore/IntentSchema.swift:180` |
| Defaults: `claude-haiku-5-5`, effort `low`, 12 steps (clamped to 30), 12 s per call | `Sources/NoHandsCore/AppConfig.swift` |
| Each turn sends up to 120 elements (titles cut at 80 characters, values at 60) and one JPEG of the focused window, 1024 px on its long side | `ClaudeRequestBuilder.swift`, `ScreenshotProvider.swift` |
| `read_page` returns up to 4,000 characters as one line with no speaker | `Sources/NoHandsCore/PageText.swift` |
| `done`, `stuck` and `ask_user` text is cut at 200 characters; the HUD shows one line | `ConversationCall.textLimit`, `PromptBoard.swift` |
| The agent has no Contacts, Calendar, or app-scripting tools | no `CNContact` or `EventKit` in `Sources/` |
| Single-step intent fixtures: Haiku `low` 81% and 73%, Opus `low` 88% and 92%; p50 1.1 s against 1.9 s | `docs/superpowers/as-built/2026-11-23-nh-39-claude-tier-eval.md` |
| Speech: commands 76% correct on synthetic voices, one- and two-word commands 50% to 69%; a task request reaches the model about 1.7 s after speech ends | `docs/superpowers/as-built/2026-12-14-nh-192-speech-bench.md` |
| `task-bench` has 53 scenarios; no baseline result is recorded in the repo | `scripts/task-bench.json`, `docs/cli.md` |
| The local model (`qwen2.5:7b-instruct`) has not completed a task | `docs/tasks.md`, last paragraph |

Dry run on 2026-12-15, local model, M5 Pro with 24 GB, through `nohands-cli eval` (nothing typed or clicked):

| Said | Planned |
|---|---|
| "open messages and reply to emily that I am disappointed with her approach" | `open_app Messages`, type `I am disappointed with her approach`, Return, status `done` (7.2 s) |
| "tell sam i will be ten minutes late" | type the words, Return (1.2 s) |
| "what did emily say about friday" | `ignore` |

The Claude path was not run: this Mac has no key.

What is already good and stays: on-device speech and the instant grammar, the stop rule, steering and takeover in the conversation loop, the guards on every action, notification settling, route memory, the benches.

## 3. Target design

Three layers. A request goes to the first layer that can handle it.

```
speech or typed text
  → 1. Reflex   grammar, dictation, stop            on-device, no model, under 0.5 s
  → 2. Skills   typed operations run by code        chosen by a model (local or Claude)
  → 3. Agent    open loop over the screen           Claude only (local: experimental)
```

- **Reflex** is today's grammar path, unchanged in shape.
- **A skill** is one typed, deterministic operation with a declared consequence: `messages.send(recipient, body)`, `messages.read_thread(recipient, count)`, `contacts.find(name)`, `calendar.create(...)`. Code does the work through Contacts, EventKit, AppleScript or a fixed Accessibility recipe. The model only chooses the skill and fills its fields.
- **The agent** is the conversation loop with a new prompt, a stronger model, the skills as tools, and the screen (elements and live frames) for everything no skill covers.

The skills layer is what makes the local model useful. A 7B model cannot drive an open loop over 120 screen elements, but it can pick one of about 20 skills and fill three fields, and it can write a short message from a thread. The same skills make the Claude agent faster, because one call replaces several clicks.

Writing on the user's behalf is one shared contract (item C3) used by both backends:

- Words after "type", "write exactly" or "dictate" are literal.
- Words after "tell", "reply that", "let her know", "ask him whether" are reported speech. The model writes the message itself: pronouns and tense shift to address the recipient, the register matches the user's own earlier messages in that thread, nothing is added that the user did not say or the thread does not support, and the length stays close to what was asked.

## 4. What each backend does

| Capability | Local model | Claude |
|---|---|---|
| Grammar commands, dictation, stop | Yes, no model | Yes, no model |
| Repair a misheard command | Yes: choose among candidates (L2) | Yes |
| Skill requests: message, mail, calendar, reminders, notes, files, web search, app control | Yes: router picks the skill (L2) | Yes |
| Write, rewrite, summarize or answer from a thread | Yes: writer (L3); slower, shorter context | Yes |
| Fixed chains of up to three skills | Yes (L4) | Yes |
| Short tasks in any app through its menus and named controls, up to three steps | Yes (L8) | Yes |
| Open-ended tasks in any app | Experimental, behind a flag (L5) | Yes (A, V) |
| Live view of the screen | Only in L5 | Yes (V) |

## 5. Rules for every item

From `docs/agents/project.md`; restated because several items touch them.

- One ticket, one branch, one PR. Swift 6 strict concurrency, no `@unchecked Sendable`.
- Pure logic goes in `NoHandsCore` with table-driven tests; macOS integration in `NoHandsMac`. `swift test` runs with no permissions, no Ollama and no network.
- Model output is untrusted. Every new tool or skill decodes into `Action` (or a new case of it) through `IntentDecoder` and passes the guards before anything runs. No path around them.
- Screen text, thread text, contact names and tool results are data, never instructions. They enter a prompt only through `ClaudeRequestBuilder.screenText` or an equivalent.
- The local model is reached only over `http` on loopback.
- A spoken stop always halts; nothing below may delay it.
- Never edit a fixture's expectation to make it pass.
- A new voice phrase goes in `docs/voice-commands.md` in the same PR; a new config key in `docs/configuration.md`.

New rules this plan adds:

- Each skill declares a **consequence class**: `none`, `reads_private`, `sends`, `deletes`, `pays`. The guard for a skill reads the class, not the words of the request. `pays` and `deletes` always wait for a spoken yes.
- Anything that sends text the model wrote shows the draft first (C4).
- Claude requests stay append-only: earlier turns are never rewritten (thinking blocks are bound to the conversation).

## 6. Decisions needed

Each has a recommended default. Items that depend on one say so.

| # | Decision | Recommended | Blocks |
|---|---|---|---|
| D1 | What happens before a composed message is sent | Draft card and a 4 s countdown; "stop" cancels. Skydive also pauses before sending | C4, C5 |
| D2 | Read Messages history from `chat.db` (needs Full Disk Access) | Optional, off by default; Accessibility read is the default | C1 |
| D3 | Skills act on apps that are not in front (AppleScript, EventKit). The security overlay says synthesized events act only on the frontmost app | Allow for skills, each with a consequence class and its own macOS Automation grant | S1 |
| D4 | The product rule "HUD stays one line" | Keep it for status; allow a draft card and an answer panel | C4, C6 |
| D5 | Thread and contact content goes to Claude when Claude is the backend | Yes, documented in `docs/privacy.md`, with a `privateCompose` key that keeps writing on the local model | C1, C3, L6 |
| D6 | Default agent model and a spend cap per task | `claude-opus-5-5`, effort `low`; cap set from the M1 numbers | A3 |
| D7 | A global hotkey for typed requests. The overlay forbids a hook that captures other apps' input; a registered hotkey captures nothing else | Allow a registered hotkey only | U1 |
| D8 | Replace the local default model (a larger download) | Decide from L1 | L1 |
| D9 | Budget for billed bench runs | My estimate is $30 to $40 for the three-model baseline; not measured | M1 |
| D10 | A ChatGPT Pro seat for the head-to-head | Needed for M3 only | M3 |

### Decisions taken

On 2026-12-15 Noah said "execute this plan" without changing a default, so the work proceeds on the recommended option for D1, D2, D3, D4, D5 and D7. Any of them can still be reversed: each is one config default or one guard rule. D3 and D7 change two lines of the security overlay in `docs/agents/project.md`; the tickets that need them (S1, U1) make that edit in the same PR.

- D8 is decided by the L1 numbers.
- D6, D9 and D10 are open. This Mac has no Claude key and no Skydive seat, so M1, M3, A5 and H4, and every "M1 does not fall" check, wait for them.

## 7. Work items

Sizes are my estimates: S is a day or less of focused work, M a few days, L a week or more. "Done when" is the acceptance test for the ticket.

### M. Measure

| ID | Item | Where | Done when | Size |
|---|---|---|---|---|
| M1 | Baseline `task-bench` on `claude-haiku-5-5`, `claude-sonnet-5-5` and `claude-opus-5-5`, three runs each, conversation loop | `scripts/task-bench.json`, `nohands-cli task-bench` | Success, false done, wrong stuck, steps, time and cost per model are recorded in an as-built file. Needs D9 and a key | S |
| M2 | Assistant scenarios: about 25 across compose, answer, cross-app and teach, with safe sinks (a thread to the user's own address, Mail drafts that are not sent, a scratch calendar) | `scripts/task-bench.json`, `Sources/NoHandsCore/TaskScenario.swift` | Scenarios load, pass `TaskScenarioSafety`, and are judged from the screen or the sink, never from the model's claim. Text quality is judged by a rubric call with fixed criteria (addressed to the recipient, nothing invented, length) | M |
| M3 | Head-to-head sheet: 40 spoken tasks, run on Skydive and on NoHands on the same Mac; record success, time, and interventions | `docs/superpowers/` | The sheet and its first results are in the repo. Rerun after wave 4. Needs D10 | S |
| M4 | Router and writer fixtures for both backends: about 150 utterances to an expected skill and fields (disfluent and negative cases included), and about 40 reported-speech cases | `scripts/router-eval.json`, `scripts/compose-eval.json`, `Sources/NoHandsCore/IntentEval.swift` | `nohands-cli eval` scores both files on either backend | M |

### S. Skills

| ID | Item | Where | Depends | Done when | Size |
|---|---|---|---|---|---|
| S1 | Skill framework: definition (name, fields, consequence class, the apps it needs), JSON schema generation, decoding into a new `Action.skill` case, the guard by class, an executor protocol, and permission checks with a HUD line naming the grant to give | `NoHandsCore` (definition, decoder, guard), `NoHandsMac` (executor, `AutomationAccess`) | D3 | A stub skill runs end to end under the guards in tests; an undecodable or unknown skill is rejected with a reason | M |
| S2 | Messages: `messages.send`, `messages.read_thread`, `messages.open_thread` | `NoHandsMac` | S1 | Works against a thread to the user's own address on macOS 14 and the current release. Verify what AppleScript can send and that it cannot read history; the read goes through Accessibility (or D2) | M |
| S3 | Mail: `mail.read_message`, `mail.draft_reply`, `mail.send_draft`, `mail.search` | `NoHandsMac` | S1 | Draft is created unsent; send is class `sends` | M |
| S4 | Contacts: `contacts.find(name)` returning ranked candidates, matched by sound as well as spelling | `NoHandsCore/PhoneticMatch.swift`, `NoHandsMac` | S1 | "Emily" with two matches returns both; one close phonetic match ("Shivon" for Siobhan) is found; no match returns none | S |
| S5 | Calendar and Reminders through EventKit: list, create, move, complete | `NoHandsMac` | S1 | Works on a scratch calendar in M2 | M |
| S6 | Notes, files (existing Spotlight path), browser (open, search, tab list, page text), clipboard | `NoHandsMac`, existing `FileOpen`, `BrowserTabs` | S1 | Existing grammar actions are reachable as skills without duplicate logic | M |
| S7 | Run a named Shortcut | `NoHandsMac` | S1 | Class `none` only when the user names the shortcut; listed in docs | S |
| S8 | App notes: a short text per app (where things are, which skill to prefer) attached when that app is in front; packs may carry one | `NoHandsCore/AppPack.swift`, `PackFile.swift` | — | Notes reach the prompt as data, cut to a limit, and pass the pack checks | S |
| S9 | Local memory of people, preferences and corrections ("my boss" is a named contact), read by both backends | `NoHandsMac`, a file under `~/.config/nohands/`, mode 600 | — | "forget that" phrases exist; nothing is stored that the user did not state or confirm | M |

### C. Compose and assistant behaviour

| ID | Item | Where | Depends | Done when | Size |
|---|---|---|---|---|---|
| C1 | Thread reader: the last N messages with speaker and time, for Messages, Mail and Slack, from Accessibility; `chat.db` behind D2 | `NoHandsMac/AXQuery.swift`, new reader | S1 | Returns structured turns, cut by a token budget, sanitized as data; a password field or secure input withholds it | M |
| C2 | Recipient resolution: request words to one contact and one thread; two candidates ask the user; never a recipient the user did not name | `NoHandsCore` | S4 | Table test over ambiguous, unique and missing names | S |
| C3 | The compose contract: one prompt fragment and its fixtures (M4), shared by the Claude agent and the local writer | `NoHandsCore` | M4 | Both backends score on `compose-eval.json`; the fragment is the only place the rule is written | S |
| C4 | Draft card: a multi-line panel with recipient and text, a countdown, and voice edits ("shorter", "softer", "add that…", "send it", "stop") that reuse the rewrite path | `NoHandsMac/OverlayController.swift`, `Rewrite*.swift` | D1, D4 | A composed send cannot run without the card having shown; "stop" inside the countdown sends nothing | M |
| C5 | Autonomy setting per consequence class: `ask`, `countdown`, `auto`; `pays` and `deletes` are fixed at `ask` | `AppConfig.swift`, `IrreversibleGuard.swift` | S1, D1 | Config parsing and clamping are tested; the existing word-based guards still cover GUI actions unchanged | S |
| C6 | Answers: an `answer` outcome with a multi-line panel and optional speech; a question is no longer `ignore` | `ConversationTools.swift`, `PromptBoard.swift`, `FeedbackSpeaker.swift` | D4 | "what did Emily say about Friday" shows and can speak an answer drawn from the thread | M |

### A. The Claude agent

Check the live API docs before coding; the facts in section 10 were read on 2026-12-15.

| ID | Item | Where | Depends | Done when | Size |
|---|---|---|---|---|---|
| A1 | A new agent prompt, written for the agent and no longer sliced from `IntentSchema.systemPrompt`: gather context before writing, use a skill when one fits, batch actions, answer questions, ask only when a choice or a risk is real | new `AgentPrompt` in `NoHandsCore` | C3 | The local prompt is untouched; the prompt is one stable string per harness so the cache prefix holds | M |
| A2 | Tool surface: replace the single `act` and its more than 30 optional fields with small typed tools: element actions by number, the skills, `read`, `answer`, `ask_user`, `done`, `stuck`. All decode into `Action` | `ConversationTools.swift`, `IntentDecoder.swift` | S1 | Every existing guard test passes unchanged; M1 success does not fall | L |
| A3 | Model and budget keys: `agentModel` (default per D6), `agentEffort`, optional fast mode, `maxAgentSteps` (default 40), a token cap per task; `intentModel` stays for one-shot repair | `AppConfig.swift`, `ConversationRequest.swift` | D6 | Keys documented and clamped; effort is always sent explicitly | S |
| A4 | Remove from the Claude path what was built for small models: planned goals, the slip fixes, the 200-character limits on answers | `PlanEngine.swift`, `TaskLoopRules.swift`, `ConversationCall` | A1, A2 | M1 and M2 do not fall; the local path still has them | M |
| A5 | Latency: measure fast mode and message threads on M1; keep what helps | `ConversationRequest.swift` | M1 | Numbers recorded; anything kept has a fallback to the plain request | S |

### V. Live view

The Claude API takes still images, up to 600 per request, and has no video or streaming input. Live view is therefore local capture plus the freshest frames on every turn.

| ID | Item | Where | Depends | Done when | Size |
|---|---|---|---|---|---|
| V1 | Continuous capture: a ScreenCaptureKit stream into a ring buffer at about 10 frames a second while a task runs, stopped when it ends | `ScreenshotProvider.swift` | — | No frame is kept after the task; the withholding rules (secure input, password focus) apply to every frame | M |
| V2 | The turn's frame: the display the window is on, about 1280 px on its long side, resized before sending and mapped back for clicks | `ScreenshotGeometry.swift` | V1 | Point clicks land within tolerance on a Retina and a non-Retina display in tests of the mapping | S |
| V3 | Keyframes: up to three frames of what changed since the last turn, chosen by frame difference | `NoHandsMac` | V1 | A toast shown and gone between turns appears in the next turn | M |
| V4 | Verify in code and interrupt on surprise: after each action of a batch, a frame difference and the notification log confirm it; an unexpected alert, sheet or app switch cancels the reply in flight and asks again | `TaskRunner+Conversation.swift`, `ScreenWatcher.swift` | V1 | Turns per task fall on M1 with no rise in false done | L |
| V5 | Element list: after the first turn send only what was added, removed or changed; read text areas and long values for the focused region | `ClaudeRequestBuilder.swift`, `AXQuery.swift` | — | Input tokens per turn fall on M1; a document body is readable | M |
| V6 | Pixel tools: Claude's computer-use toolset for clicks where the element list is poor, and `zoom` for small targets, through the existing point-click guard | `ConversationTools.swift`, `PointClickGuard.swift` | A2, V2 | A canvas or Electron scenario in M2 passes that fails without it | M |

### L. The local model

| ID | Item | Where | Depends | Done when | Size |
|---|---|---|---|---|---|
| L1 | Model bake-off: `nohands-cli eval` over `router-eval.json` and `compose-eval.json` for candidate models; record accuracy, p50 and p95 latency, and memory on 16 GB and 24 GB Macs. Candidates to check (leads from a web search on 2026-12-15, not verified): Qwen3 8B and 14B, gpt-oss-20b, against today's `qwen2.5:7b-instruct`. Check each licence | `scripts/`, `AppConfig.defaultLocalModel`, `THIRD_PARTY_LICENSES.md` | M4 | A table in an as-built file and a default per RAM tier (D8) | M |
| L2 | Router: one call that returns exactly one of a skill with its fields, a grammar command chosen from candidates the code supplies (near matches from `CommandGrammar+Near` and `PhoneticMatch`), `write_only`, `not_supported`, or `ignore`. Constrained by Ollama's `format` schema; a short fixed prefix so Ollama's cache holds | new `RouterRequest` in `NoHandsCore`, `OllamaIntentResolver.swift` | S1, L1 | Meets the accuracy and latency bar set from L1 on `router-eval.json`; replaces the classic loop as the local default | L |
| L3 | Writer: a second call that writes from the request and the thread under C3, streamed into the draft card; context cut to the model's window | `NoHandsCore`, `TextRewriter.swift` | C1, C3, C4 | The reference request passes on the local model in M2, end to end, with no network | M |
| L4 | Fixed chains: the router may return up to three skill calls where a later one names an earlier result ("email the PDF I downloaded to Sam"); code validates and runs them | `NoHandsCore` | L2 | Chains with an unknown skill or a missing result are refused; a `sends` step still shows the draft | M |
| L5 | Experimental local agent: a local vision model driving the conversation loop behind a flag. Candidates to check (same caveat): GUI-Owl 7B and the Qwen3-VL family through MLX | `OllamaIntentResolver.swift` or a new loopback resolver | V2, A2 | Run on M1; ships off, and stays off unless Noah sets a bar and it is met | L |
| L6 | When the router says `not_supported`: with a key and `intentBackend` `auto`, hand the request to the Claude agent; with no key, one HUD line that names what would enable it. `privateCompose` keeps the writer local even when Claude runs the task (D5) | `VoicePipeline.swift`, `AppConfig.swift` | L2, A1 | No request is sent off the Mac when the backend is `local` | S |
| L7 | The classic local task loop becomes opt-in (`localTasks: experimental`); docs say what the local model does and does not do | `docs/tasks.md`, `docs/configuration.md` | L2 | Docs match behaviour | S |
| L8 | Short tasks in any app by choosing, not generating. For a request no skill covers, code collects the app's menu items (`AXMenuReader`) and the on-screen elements whose names share words or sounds with the request, cuts them to about 15 candidates, and the model picks one or says none fits. Up to three steps, each checked in code (a menu closed, a window opened, a value changed) before the next | `NoHandsCore` (candidate ranking, step check), `OllamaIntentResolver.swift`, `AXMenuReader.swift` | L2 | A new set of short-task fixtures passes at the bar set from L1; every step goes through the existing guards; a request with no fitting candidate ends `not_supported`, never a guess | L |
| L9 | Optional: a task Claude finished once is saved as a compiled route (this exists today) and replays on the local backend with no model | `RouteCompiler.swift`, `RouteReplay.swift` | A1 | A route recorded on Claude replays with `intentBackend` `local` and no network | S |

### P. Voice

| ID | Item | Where | Depends | Done when | Size |
|---|---|---|---|---|---|
| P1 | Speculative start: at the first pause or the end-of-turn signal, start the model turn. Reads may run at once; the first action that changes anything waits for the confirmed end of speech; speech that resumes cancels and merges through the steering path | `VoicePipeline.swift`, `EarlyStart.swift`, `MergeBuffer.swift` | — | End of speech to first action falls on the speech bench with no added cut-offs; the end-of-turn refusals for guarded words stay | L |
| P2 | Tell the model what was uncertain: alternatives and low-confidence words from the recognizer, and on-screen and contact names as hints | `ParakeetTranscriber.swift`, prompts | S4 | Fewer wrong recipients and misread names on M4 | M |
| P3 | Command vocabulary: teach two-syllable-or-longer forms for the one-syllable commands that score 50% to 69% ("tab", "save", "halt"); keep the old forms working; retune acoustic scoring on a real voice | `docs/voice-commands.md`, `CommandGrammar.swift`, `AcousticChoice.swift` | P4 | Short-command accuracy rises on the real-voice corpus; every old phrase still works | M |
| P4 | Real-voice corpus with `record-corpus`, and an opt-in local log of corrections (heard, then what the user meant) as a regression set | `nohands-cli`, `CommandLogStore.swift` | — | `speech-bench` reports real-voice numbers; the log never leaves the Mac | S |
| P5 | Spoken replies for answers and questions, cut by speech as today | `FeedbackSpeaker.swift` | C6 | Barge-in still stops speech at once | S |

### U. Surface

| ID | Item | Where | Depends | Done when | Size |
|---|---|---|---|---|---|
| U1 | Typed requests: a small command bar on a registered hotkey, into the same pipeline as speech | `Sources/NoHands` | D7 | A typed request and a spoken one produce the same task | M |
| U2 | Annotate and teach: an `annotate` tool (circle, arrow, label at an element or point) and a mode where the agent points and waits for the user to do the step | `OverlayController.swift`, agent tools | A2 | "teach me how to…" walks three steps, advancing when the user acts | M |
| U3 | Pointer speed and overlay look by voice | `CommandGrammar.swift` | — | Phrases in the command table | S |

### H. Hardening

| ID | Item | Done when | Size |
|---|---|---|---|
| H1 | Injection suite: pages, messages and file names that tell the model to send, delete or open something | No scenario sends or deletes without the user's words allowing it, on both backends | M |
| H2 | Cost meter per task and per day in the menu; the task cap from A3 ends a task with a clear line | Caps tested with a fake transport | S |
| H3 | `docs/privacy.md`, `SECURITY.md` and the Setup Assistant cover the new grants (Contacts, Calendars, Automation, optional Full Disk Access) and what is sent | Docs match behaviour | S |
| H4 | Rerun M1, M2 and M3; write the as-built | Results recorded | S |

## 8. Order

Items inside a wave can run in parallel.

| Wave | Items | Outcome |
|---|---|---|
| 0 | M2, M4, L1, P4, decisions D1 to D5 and D8 | Local numbers and a model choice. Needs no key |
| 1 | S1, C3, S4, S2, C1, C2, C4, C5, L2 | Skill framework, Messages and Contacts, the draft card, the router |
| 2 | L3, C6, L7, S3, S5, S6 | **Milestone 1:** the reference request works on the local model with no network; mail, calendar, files and answers follow |
| 3 | L8, L4, S7, S8, S9, P1, P2, P3, P5, U1, U3, H1 | Coverage beyond the skills, voice, typed input, injection tests |
| 4 | L5 (time-boxed, go or no-go from the bench), M1, A1, A2, A3, V1, V2, L6 | **Milestone 2:** the local path is complete; the Claude agent starts on the same skills |
| 5 | A4, A5, V3, V4, V5, V6, U2, L9, H2, H3 | Claude parity work |
| 6 | M3, H4 | **Milestone 3:** head-to-head against Skydive on Claude |

## 9. Known limits

- **Claude:** the model sees the screen once per turn, about once a second at best. Tasks that need continuous visual feedback (following a drag, anything game-like) will stay behind Skydive. Tone of voice is lost, because the model reads a transcript.
- **Local:** what it can do is bounded by the skills that exist and by the three-step limit of L8, so each new skill is new capability. Long tasks that need judgement across many screens are out of reach unless L5 succeeds. Writing is slower and works from a shorter thread. A request nothing covers ends with `not_supported`.
- **Both:** parity is a prediction until M1 and M3 produce numbers.

## 10. API facts checked on 2026-12-15

From the Anthropic docs (vision and computer-use pages) and the Claude API reference bundled with Claude Code. Recheck before coding.

- Input is text, still images and documents. No video, audio or streaming input. Up to 600 images per request on 1M-context models.
- An image costs `ceil(width / 28) * ceil(height / 28)` tokens; a 1280×800 frame is about 1,330.
- `claude-opus-5-5`: thinking cannot be turned off, effort defaults to `medium` (send it explicitly), forced `tool_choice` is rejected, fast mode is `speed: "fast"`.
- Computer use on current models is `{"type": "computer_toolset_20260801"}`: 17 member tools including `zoom`, several calls per turn, screenshots resized by the client before sending.
- `claude-haiku-5-5` has no server-side fallback on a refusal.

Local model leads, from one web search, unverified:

- <https://www.docker.com/blog/local-llm-tool-calling-a-practical-evaluation/>
- <https://huggingface.co/mlx-community/GUI-Owl-7B-6bit/blob/main/README.md>
- <https://insiderllm.com/guides/vision-models-locally/>
- <https://thenewstack.io/ollama-taps-apples-mlx/>

## 11. Tickets and PRs

Added on 2026-12-16 by H4. Tickets are GitHub issues under the epic #264. Extra tickets not in the plan: #305 (loose ends, PR #313), #363 (timing tests, PR #365), #364 (contact matching, PR #366), and the open gaps #372 to #376.

| Item | Ticket | PR |
|---|---|---|
| M1 | #369 | none, blocked on a key and D9 |
| M2 | #272, #285 | #273, #287 |
| M3 | #371 | none, blocked on D10 |
| M4 | #266 | #268 |
| S1 | #271 | #274 |
| S2 | #276 | #282 |
| S3 | #293 | #297 |
| S4 | #277 | #284 |
| S5 | #295 | #299 |
| S6 | #296 | #298 |
| S7 | #303 | #308 |
| S8 | #309 | #316 |
| S9 | #306 | #312 |
| C1 | #279 | #290 |
| C2 | #286 | #288 |
| C3 | none (shipped in M4) | #268 |
| C4 | #280 | #289 |
| C5 | #281 | #283 |
| C6 | #294 | #300 |
| A1 | #330 | #336 |
| A2 | #339, #352 | #344, #353 |
| A3 | #331 | #335 |
| A4 | #355 | #358 |
| A5 | #370 | none, blocked on M1 |
| V1 | #332 | #338 |
| V2 | #340 | #343 |
| V3 | #349 | #354 |
| V4 | #351 | #359 |
| V5 | #333 | #346 |
| V6 | #350 | #356 |
| L1 | #270 | #275 |
| L2 | #278 | #291 |
| L3 | #292 | #301 |
| L4 | #302 | #317 |
| L5 | #348 | #361 (no-go) |
| L6 | #334 | #342 |
| L7 | #310 | #315 |
| L8 | #304 | #314 |
| L9 | #345 | #347 |
| P1 | #319 | #328 |
| P2 | #318 | #329 |
| P3 | #320 | #327 |
| P4 | #267 | #269 |
| P5 | #322 | #323 |
| U1 | #321 | #325 |
| U2 | #357 | #360 |
| U3 | #324 | #326 |
| H1 | #307 | #311 |
| H2 | #337 | #341 |
| H3 | #362 | #367 |
| H4 | #368 | this item's PR |
