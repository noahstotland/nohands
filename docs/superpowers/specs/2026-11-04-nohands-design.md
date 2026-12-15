# NoHands: Voice-Only macOS Control — Design Spec

**Date:** 2026-11-04
**Status:** Draft, written from the user's brief without a brainstorming session. Decisions marked *(assumption)* were made by the planner and are the ones most worth challenging.

## 1. Goal

A menu-bar macOS app that operates the whole computer by voice alone (dictation, keys, mouse, natural-language commands), fast enough to replace a keyboard and mouse. Targets macOS 14.5+, Apple Silicon. Only the LLM path uses the network.

## 2. Non-goals

- Wake word. The app always listens; "go to sleep" / "wake up" gate it (optional attention word, NH-12).
- Vision fallback (shipped later, NH-41), LLM polish of dictation, custom vocabulary (shipped later, NH-56), Intel, notarization.

## 3. Architecture

Mic (16 kHz mono, echo cancellation unless `echoCancellation` is false) → Silero VAD → Parakeet TDT v2 (partial transcripts every 150–250 ms while speaking, shown in the HUD; the wait after speech is chosen per command by `EndpointPolicy`, and a stable stop partial halts a running task outside the queues, NH-205; with `endOfTurnModel` on, FluidAudio's Parakeet EOU 120M hears each utterance's first 4 s and, when it marks the end, lets a complete non-destructive command or a task request close sooner, never while a task runs or NoHands speaks, NH-228; while busy, near misses of a stop count too and a released stop acts before an earlier utterance's speaker check, NH-227) → vocabulary rewrite (`vocabulary` config key); with `acousticScoring` on (NH-219), a short command-mode utterance that is not an exact command (or names something not on screen after `click`/`open`) is scored on-device by FluidAudio's Parakeet CTC 110M against known phrases, on-screen and app names after `click`/`open`, and stops while a task runs, never in dictation, while words are held or with an attention word → mode machine → dictation formatter, or command grammar (unmatched text is checked against `macros` names, then goes to the Claude resolver) → action executor. With `speakFeedback` not `off`, a task's finish line is spoken (through the capture engine, so echo cancellation removes it) and a transcript that repeats it is dropped before routing; a stop phrase is never dropped. With a voice print enrolled (NH-220, `~/.config/nohands/voiceprint.json`), each finished utterance's audio is embedded on-device (FluidAudio CAM++) after the echo check and dropped unless it matches the print (`speakerThreshold`, `speakerShortThreshold`, `speakerConfidentThreshold`); while NoHands speaks, and for 1 s after, speech closer to its own voice is dropped too. A stop phrase is never scored (while busy, near misses of one count too, NH-227), and a check that cannot run accepts the utterance.

- **One vocabulary.** `Action` is the enum every stage produces or consumes. A new capability adds a case in grammar, LLM decoder and executor.
- **Grammar first, LLM second.** The common path is local (< 1 ms) and works offline. An untypeable `spell` phrase is rejected, not sent to the LLM.
- **Targets resolve late.** `numbered(42)` means grid cell or label, by which overlay is visible.

## 4. Modes and menu

- `command` (default): every utterance is a command (with `attentionWord` set, only those starting with it; with a voice print enrolled, only those in the enrolled voice, a stop excepted, while the speaker check can run).
- `dictation`: everything is typed except "stop dictating", "command mode", "scratch that", "delete word", "delete that" and the text edits (`select the last sentence`, `delete <words>`, `replace x with y`, `go to the end of the line`, `uppercase that`; a phrase edit whose words are not in the field is typed as dictation).
- `sleep`: everything ignored except "wake up".

The menu bar shows the mode in a word: `Listening` (command mode), `Dictating`, `Asleep`, or `Paused` (NH-239). The menu has Start at Login, Status Bar, Packs (turn an installed pack on or off, remove it, Browse… and Check for pack updates for the registry; install from a file with `nohands-cli pack add`, see `docs/app-packs.md`), Model (`Claude|Local|Off`, no restart, saves `intentBackend`), Speak Feedback (`Off|Outcomes|All`, no restart, saves `speakFeedback`), Enroll My Voice… (Enroll My Voice Again… once enrolled) and Delete Voice Print (shown when a print exists, NH-220), Open config.json…, Recent commands (last 50, with Clear Log, which deletes `command-log.json`, and Keep Command Log, which stops new entries, no restart, saves `commandLog`) and View Logs…. The log is `~/.config/nohands/command-log.json`, local only, mode 600.

## 5. Command grammar and dictation

Input is tidied first (hesitations, a leading "okay"/"so"/"please" and a closing "please"/"thanks" dropped), then lowercased and stripped of `.,!?`; a lone hesitation or backchannel sound (`hmm`, `uh huh`) matches nothing; if the tidy words fail, a folded form (hyphens, accents, compounds joined or split to the phrase table's spelling) is tried, then a first verb written with `-ed` or `-s` in its base form as a guess, then in command mode a near miss of one phrase (NH-191, NH-214, `docs/voice-commands.md`). In a number slot "won" means 1, "to"/"too"/"tu" mean 2, "for"/"fore" mean 4 and "ate" means 8.

| Phrase | Action |
|---|---|
| `type <words>` | `.typeText(formatted words)` (through DictationFormatter) |
| `spell <tokens>` | `.typeText(string)`: letters, letter-name homophones, NATO words, digits, `space`/`dash`/`dot`/`underscore`/`at sign`; `capital` uppercases the next letter. One unknown token or a dangling `capital` types nothing |
| `press <modifiers…> <key>` e.g. "press command shift s" | `.pressKey(KeyChord)` |
| `enter`, `tab`, `escape`, `space`, `delete` / `backspace`, `forward delete`, `up`/`down`/`left`/`right` | `.pressKey` of that key |
| `undo`, `redo`, `copy`, `paste`, `cut`, `select all`, `save`, `find`, `new tab`, `close tab`, `close window`, `quit app`, `switch app`, `spotlight`, `delete word` | the standard ⌘ shortcut (`redo` = ⇧⌘Z, `switch app` = ⌘⇥, `spotlight` = ⌘␣, `delete word` = ⌥⌫); `delete line` and other spoken text edits are in the voice commands page (`docs/voice-commands.md`) and the NH-54 spec |
| `find <words>`, `scroll to <words>` | `.findOnPage(words, movePointer: true)`; bare `find` stays ⌘F, and `scroll to` an end of the page or a direction goes to the LLM |
| `click` | `.click(.cursor)` left, count 1 |
| `double click`, `triple click` | count 2 / 3 |
| `right click`, `middle click` | button |
| `click <n>` | `.click(.numbered(n))` |
| `click <name>` (anything else after "click") | `.click(.element(named: name))` |
| `hold click` / `release click` | `.pressMouse(.left)` / `.releaseMouse(.left)` |
| `move <up/down/left/right> [<n>]` | `.moveCursor(.relative(dx,dy))`, default 50 px |
| `move to <n>` | `.moveCursor(.numbered(n))` |
| `scroll <up/down/left/right> [<n>]` | `.scroll(direction, amount)`, default 5 lines, max 50 |
| `grid` / `show grid` | `.showGrid` |
| `zoom <n>` | `.zoomGrid(n)` (subdivide cell n with a fresh 10×8 grid) |
| `numbers` / `show numbers` / `show labels` | `.showLabels` |
| `hide` / `hide grid` / `hide numbers` / `cancel` | `.hideOverlay` |
| `open <app name>` | `.openApp(name)` |
| `start dictating`, `dictation mode`, `stop dictating`, `command mode`, `go to sleep`, `wake up` | `.setMode(...)` |
| anything else (except a `spell` with an unknown word, which is rejected on the HUD and never sent to the LLM) | unmatched → macro name (command mode, whole phrase) → LLM |


Spoken tokens → characters: `period` `.`, `comma` `,`, `question mark` `?`, `exclamation point|mark` `!`, `colon` `:`, `semicolon` `;`, `dash` ` - `, `hyphen` `-`, `open quote` `"`, `close quote` `"`, `open paren` `(`, `close paren` `)`, `new line` `\n`, `new paragraph` `\n\n`. No space before `.,?!:;)`; space after them when followed by a word; capitalize the first letter of the utterance and of any word following `.`, `?`, `!`, or a newline. Across utterances, `DictationSession` inserts a leading space when the previous insertion ended in a word character and the new text starts with one. Parakeet already emits punctuation and casing; the formatter preserves it and only adds what is spoken.

The voice command table in `docs/voice-commands.md` is the user-facing list; the table above is the grammar contract.

- `spell` takes letters, NATO words, digits and symbol words; one unknown token or a dangling `capital` types nothing.
- `find <words>` and `scroll to <words>` find on the page; bare `find` is ⌘F.
- `move` defaults to 50 px; `scroll` to 5 lines, max 50. `zoom <n>` puts a fresh 10×8 grid inside cell n.
- Dictation: spoken punctuation becomes characters; capitalize the utterance start and after `.`, `?`, `!`, newline; add a leading space between utterances when both sides touch words.

## 6. Mouse targeting

- **Grid:** 10×8 on the screen with the pointer, cells 1–80; zoomed cells are about 15×12 px.
- **Labels:** numbered badges on actionable accessibility elements of the frontmost app: named ones plus untitled controls (buttons, pop-ups, checkboxes, radios, fields, sliders, links, tabs), each covering only its visible part (clipped to its window, scroll area and web page). Elements of a window behind the focused one that it wholly covers are dropped; floating panels never are. Depth limit 30, budget 150 ms and 2000 nodes (a browser, or any app that ships an Electron or Chromium framework: 600 ms and 5000, web area first, with `AXManualAccessibility` set). Deduplicated by frame, ordered menu bar, overlays (sheet, popover, open menu), focused window, other windows, then capped at 200.
- **By name:** `click <name>` matches title, description or value: exact, then a near miss of one title (two close titles click neither; Send, Delete, Quit, Cancel and similar titles are never near-matched), then prefix, then contains (3 characters or more); a trailing `button`, `link`, `field`, `checkbox` or `icon` is dropped when nothing matched.
- **Typing:** `CGEvent` Unicode events, at most 20 UTF-16 units per chunk, split on `Character` boundaries so emoji are never torn. No clipboard use.

## 7. LLM intent resolution

- **Provider:** Anthropic Messages API over raw HTTPS (no Swift SDK), `anthropic-version: 2026-10-21`, beta `server-side-fallback-2026-07-01`.
- **Model:** default `claude-haiku-5-5` at effort `low` (NH-95, for cost); `intentModel` and `intentEffort` override. Haiku has no fallback, so a declined request fails.
- **Request:** cacheable `system` prompt; one user turn with frontmost app, mode, up to 60 visible element titles with label numbers, then the transcript. `max_tokens` 2048. Output is forced to a JSON schema.
- **Schema:** `{intent, status, actions}`, all required; `actions.items` is an `anyOf` of 13 closed branches, every field required (`""` or `0` means omitted). Anthropic rejects one flat 32-field object and one branch per kind (NH-104 spec). Ollama still gets flat `ActionJSON`. No recursion or numeric constraints.
- **Task loop (NH-206):** with Claude and `taskLoop` `auto` (the default) or `conversation`, a task is one streamed conversation with four tools (`act`, `done`, `stuck`, `ask_user`). It has no forced schema, `max_tokens` 8192, one cache breakpoint on `system` plus automatic caching for the growing tail, and, with `taskScreenshots` on, a picture of the focused window (at most 1024 px) in the first turn and each results turn, unless withheld (see Privacy). The Request and Schema bullets describe the classic loop (`taskLoop` `classic` and the local backend). (NH-227) Words said while a task runs that add to or correct it go with the next turn (a correction cuts off the streamed reply first); a takeover pauses the task until "continue" (`takeoverPauseSeconds`); with `earlyStart`, a longer request that can only be a task reads the screen while it is still spoken and sends one warm-up request (system prompt and tools only, `max_tokens` 0).
- **Prompt rules:** fewest actions; ambiguous requests return `ignore`.
- **Failures:** each call has `llmDeadlineMs` (12 s; `localLlmDeadlineMs` on Ollama). In a task, a timeout, lost connection, 429 or 5xx is retried up to twice while a retry can end within 2.5 times that deadline; a reply cut off at `max_tokens` is asked again once with 4096; a reply with an unreadable action or no valid status runs nothing and is asked again, and two in a row end with "didn't catch that" (NH-194). A refusal or any other error gives no actions and a short reason (`timed out`, `no network`, `LLM error (<code>)`, "didn't catch that"). A missing key disables the path with a one-time notice. In the conversation loop, a malformed-request 400, or a stream that breaks after an action ran, finishes the task in the classic loop from the same screen. Two malformed-request rejections in a session keep every later task on the classic loop until relaunch. A picture the API refuses is dropped and the turn sent again once.

## 8. Configuration

`~/.config/nohands/config.json`, all keys optional (`docs/configuration.md` lists them); `ANTHROPIC_API_KEY` wins over `anthropicAPIKey`. Defaults: `asrModelVersion` `v2` (English; `v3` multilingual), `silenceMs` 1000 (raised from 350 to allow pauses mid-command), `earlySilenceMs` 350 (ends a complete grammar command early, except destructive and confirm commands, which wait `silenceMs`; 0 = off), `shortPauseMs` 200 (stop phrases and easy-to-undo commands; 0 = off), `partialTranscripts` true, `endOfTurnModel` true, grid 10×8, `moveStepPx` 50, `scrollStepLines` 5.

## 9. Latency budget (grammar path)

- End of speech 200 ms for stop phrases and easy-to-undo commands (`shortPauseMs`), 350 ms for other complete commands (`earlySilenceMs`); destructive and confirm commands, open-ended commands and the rest wait `silenceMs` (NH-205), except a command naming one whole known element, app, menu item or tab, which closes at `earlySilenceMs` (NH-218), as do a front app pack's non-destructive commands, a known site name, and commands an optional number or argument may follow, which are then held `mergeWindowCompleteMs` to join it (NH-228). With `endOfTurnModel` on, the end-of-utterance model may close a complete non-destructive command or a task request as early as the short pause, never while a task runs or NoHands speaks (NH-228). Parakeet on ≤ 5 s, M1 Pro: ≤ 250 ms. Grammar plus executor ≤ 20 ms.
- Browser `show numbers` and `click <name>` add up to about 450 ms, plus a 600 ms settle the first time a Chromium browser or Electron app is walked.
- **Total ≤ 650 ms**. The LLM path adds 1–3 s.

## 10. Permissions and packaging

`scripts/bundle.sh` builds `NoHands.app` (`LSUIElement`, `dev.nohands.app`), signed with `$CODESIGN_IDENTITY` (default ad-hoc). Accessibility trust follows the signature, so ad-hoc builds need re-granting each rebuild.

## 11. Acceptance (manual, end to end)

1. Launch `NoHands.app`, grant both permissions; the menu bar shows `Listening`.
2. In TextEdit say "start dictating", then "hello world period this is a test exclamation mark new line second line". TextEdit shows `Hello world. This is a test!⏎Second line`.
3. Say "stop dictating", "select all", "copy", "open safari", "new tab", "press command l", "type news dot ycombinator dot com", "enter". Safari loads the page.
4. Say "show numbers", then "click <n>" on a visible link: it opens. Say "grid", "zoom 35", "click 40": the pointer clicks inside the sub-cell.
5. Say "scroll down 10", "hold click", "move down 100", "release click": a drag happens.
6. Say "go to sleep", "click" (nothing happens), "wake up", "click" (click happens).
7. With an API key set, say "make this window full screen" (unmatched by the grammar): the model returns `press_key control command f` and the window toggles.
8. The console shows per-utterance latency lines; grammar-path totals are under 650 ms for complete grammar commands that are not destructive or confirm, and for stop phrases (early close NH-36, short pause NH-205).
