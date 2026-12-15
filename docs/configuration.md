# Configuration

Every setting, with defaults and ranges. Back to the [README](../README.md). Task behaviour is in [Tasks](tasks.md); data handling is in [Privacy](privacy.md).

Optional file `~/.config/nohands/config.json`; every key may be omitted. Changes apply after a restart, except `intentBackend` set from the Model item and `speakFeedback` set from the Speak Feedback item or by voice, and `commandLog` set from Recent commands > Keep Command Log. Invalid JSON falls back to defaults and is flagged in the menu.

| Key | Default | Range / values |
|---|---|---|
| `anthropicAPIKey` | none | `sk-ant-...` |
| `intentModel` | `claude-haiku-5-5` | any Claude model id |
| `intentEffort` | `low` | `low` … `max` |
| `intentBackend` | `auto` | `auto`, `claude`, `local`, `off` |
| `localModel` | `qwen2.5:7b-instruct` | any Ollama model |
| `ollamaURL` | `http://127.0.0.1:11434` | loopback `http` only |
| `asrModelVersion` | `v2` | |
| `silenceMs` | `1000` | |
| `earlySilenceMs` | `350` | `0` turns off |
| `shortPauseMs` | `200` | 0 to 1000; `0` turns off. The pause after which an easy-to-undo command acts (see Pausing mid-command) |
| `partialTranscripts` | `true` | `false`: no words in the HUD while you speak, no instant stop, no short pause. The waits by command stay (see Pausing mid-command), except that a command an optional number or argument could follow ("volume up", "right click") waits the full silence, as nothing would hear the number coming |
| `endOfTurnModel` | `true` | The end-of-utterance model may close a complete command or a request sooner when it hears you finish (see Pausing mid-command). Downloads the model (about 215 MB) on first use; `false` waits by silence only. Ignored when `partialTranscripts` is `false` |
| `mergeWindowMs` | `500` | `0` acts at once |
| `mergeWindowUnfinishedMs` | `1500` | `0` acts at once |
| `mergeWindowCompleteMs` | `600` | `0` to `mergeWindowUnfinishedMs` |
| `gridColumns` | `10` | |
| `gridRows` | `8` | |
| `moveStepPx` | `50` | |
| `scrollStepLines` | `5` | |
| `pointerGlideMs` | `100` | 0 to 300; how long the pointer takes to glide to a click or move target, so you can follow it; `0` jumps |
| `stopOnUserInput` | `true` | `false` lets a task keep going while you use the keyboard, mouse or trackpad; see [Tasks](tasks.md#multi-step-tasks) |
| `takeoverPauseSeconds` | `60` | 0 to 600; how long a task you took over waits for "continue" (conversation loop); `0` stops it at once |
| `earlyStart` | `true` | `false` waits for the end of a request before reading the screen or warming up Claude; see [Tasks](tasks.md#multi-step-tasks) |
| `maxTaskSteps` | `12` | 1 to 30 |
| `maxMediaTaskSteps` | `24` | 1 to 30 |
| `llmDeadlineMs` | `12000` | 2000 to 60000 |
| `settleMs` | `3000` | 0 to 10000 |
| `settleQuietMs` | `150` | 0 to 2000 |
| `maxObservedElements` | `120` | 10 to 300 |
| `localLlmDeadlineMs` | `30000` | 2000 to 120000 |
| `localMaxObservedElements` | `40` | 10 to 300 |
| `echoCancellation` | `true` | |
| `speakFeedback` | `off` | `off`, `outcomes`, `all` |
| `attentionWord` | `""` | up to three words |
| `speakerThreshold` | `0.55` | 0 to 1; used only with an enrolled voice; see Speaker verification below |
| `speakerShortThreshold` | `0.5` | 0 to 1, at most `speakerThreshold`; the bar for under a second of speech |
| `speakerConfidentThreshold` | `0.57` | 0 to 1, at least `speakerThreshold`; the bar for commands that close, delete, send, lock or ask first |
| `visionFallback` | `false` | the classic loop's picture on a failed step; see [Tasks](tasks.md#multi-step-tasks) |
| `taskLoop` | `auto` | `auto` and `conversation` run Claude tasks as one conversation with tools; `classic` keeps one request per step; the local model always uses `classic`; see [Tasks](tasks.md#multi-step-tasks) |
| `taskScreenshots` | `true` | with Claude and the conversation loop, each step sends a picture of the focused window; `false` sends none and refuses point clicks (a point click on a window's close, minimize or zoom button or a tab's close box is refused unless the request asks for it); see [Privacy](privacy.md) and [Tasks](tasks.md#multi-step-tasks) |
| `followUpWindowMs` | `30000` | 0 to 120000; `0` turns follow-ups off |
| `confirmDone` | `true` | `false` ends a task as soon as the model says `done` in the same step as actions, without the extra look at the screen; such a task saves no route; see [Tasks](tasks.md#multi-step-tasks) |
| `routeMemory` | `true` | `false` stops saving and using routes for finished tasks (an existing `routes.json` is left as is); see [Tasks](tasks.md#multi-step-tasks) |
| `routeReplay` | `true` | `false` never replays a saved route without the model (routes are still saved and hinted); needs `routeMemory`; see [Tasks](tasks.md#multi-step-tasks) |
| `commandLog` | `true` | `false` records no new commands; entries already in the log stay until you choose Clear Log. The menu's Recent commands > Keep Command Log changes it live and saves it here; see [Privacy](privacy.md) |
| `vocabulary` | `[]` | up to 200 entries; see Vocabulary |
| `macros` | `{}` | up to 50 macros of 20 steps; see Macros |
| `packRegistryURL` | none set | an `https` address with a public host and no user or password; `""` turns the registry off; see the Pack registry note below |
| `packRegistryKey` | none | the registry's public key (base64); needed for any registry you set |

The agent-desktop keys are under [agent-desktop harness keys](#agent-desktop-harness-keys).

- **API key.** `ANTHROPIC_API_KEY` overrides the file but reaches the app only from a terminal or after `launchctl setenv ANTHROPIC_API_KEY ...`. The menu's key item writes the file with mode 600 (folder 700; by hand `chmod 600 ~/.config/nohands/config.json`) and refuses a symlink or invalid JSON; the Model item does the same for `intentBackend` but keeps an existing file's mode (a new file is 600). The key is never shown again. A launch warning is logged if others can read a file holding a key. Open config.json… creates `{}` if missing, never edits an existing file.
- **Claude line in the menu** reads the config alone: `Claude: key set (config.json)`, `Claude: no key, using the local model`, `Claude: not used (intentBackend = local)`. Check Claude connection sends a one-token request: `Claude: connected at 14:32` or `Claude: key rejected at 14:32, check anthropicAPIKey`. Details: `docs/superpowers/specs/2026-11-09-nh-103-claude-status-menu-design.md`.
- **Session total:** once Claude has made a call, a second line shows the running total for this app session, e.g. `Claude this session: 14 calls, 31k in, 9k cached, 2k out` ("in" is fresh input including cache writes, "cached" is cache reads). It counts every call that got a reply, including the connection check and stopped tasks, resets when NoHands restarts (not on config reload or backend change), and holds counts only, never text. Details: `docs/superpowers/specs/2026-11-15-nh-112-token-usage-design.md`.
- **Pack registry.** `packRegistryURL` is where **Packs > Browse…**, **Check for pack updates** and `nohands-cli pack search|install|update` look for packs ([App packs](app-packs.md#get-packs-from-a-registry)). With no value, no registry is chosen yet and nothing is fetched; `""` turns it off. An address that is not `https`, or has a private host, is refused and the menu says why. `packRegistryKey` is the registry's public key, which its publisher gives you (base64 of 32 bytes); NoHands trusts only a list signed by that key. With a registry address but no key, the menu shows `Registry: no key` and nothing is fetched. Neither key is a secret. Nothing is fetched until you open Browse, check for updates or run a pack command.
- **Echo cancellation.** `echoCancellation` removes what the Mac's speakers play (macOS voice processing); set `false` if an external audio interface clashes. With it off, or when macOS refuses it, NoHands' own voice (see `speakFeedback`) plays through the system output and the microphone hears it: the transcript filter still drops what repeats the spoken line, but a `stop` said over its voice may be misheard and need saying again. The same filter has a cost with echo cancellation on: a `yes` or an answer said while NoHands is speaking its line, or within a second after it, can be dropped as an echo and may need repeating.
- **Spoken feedback.** `speakFeedback` is `off` (nothing is spoken, no speech engine is started), `outcomes` (how a task, macro or rewrite ended: `Done: open the menu.`, `Stuck: no Raptors game listed.`) or `all` (also the model's questions, `Say yes to send.`, and the full text of a line that holds something the task read or rewrote, cut at 300 characters). Below `all` such a line is just `Done.`, `Stuck.` or `Failed.`. Grammar commands, `stopped` and `dropped` stay silent, and nothing is spoken in dictation mode, in sleep or while paused. The menu's Speak Feedback item and the voice phrases (see [Voice commands](voice-commands.md)) change it at once with no restart and save it here. The voice and rate follow System Settings > Accessibility > Spoken Content. Details: `docs/superpowers/specs/2026-11-16-nh-60-spoken-feedback-design.md`.
- **Speaker verification.** With a voice enrolled (**Enroll My Voice…** in the menu, or `nohands-cli enroll`), each finished utterance is scored against your voice print: a cosine score from 0 to 1, where your own voice scores about 0.8 to 0.9 and other voices well below. Below `speakerThreshold` the utterance is ignored (`another voice ignored` on its row). Under a second of speech the score is less reliable, so `speakerShortThreshold` applies; a command that closes, quits, deletes, sends, locks or asks first always needs `speakerConfidentThreshold`. `stop` (and the other stop phrases) is accepted from any voice. While NoHands speaks, and for a second after, speech that sounds more like NoHands' own voice than yours is ignored too (`own voice ignored`). If it ignores you, lower the thresholds a little or enroll again in the room you use; `nohands-cli enroll --score <wav>` shows how a recording scores. Without a voice print these keys do nothing. Read at launch; restart to apply changes. Details: `docs/superpowers/specs/2026-12-14-nh-220-speaker-verification-design.md`.
- **Attention word.** `attentionWord` (empty = off): command mode acts only on utterances starting with it (`computer, new tab` works, `new tab` alone does nothing). More than three words, or a stop phrase, counts as off. `stop`, `wake up` and the dictation escapes (`stop dictating`, `command mode`) work with or without it. Details: `docs/superpowers/specs/2026-11-05-nh-12-attention-word-design.md`.
- **Vocabulary.** `vocabulary` lists words the recognizer mishears; every transcript has each misheard spelling swapped for the right one before anything acts on it:

  ```json
  "vocabulary": [
    { "hear": "raptures", "say": "Raptors" },
    { "hear": ["stream east", "streem east"], "say": "StreamEast" }
  ]
  ```

  `hear` is a string or a list of up to 10 spellings of up to five words each (past 10, the rest are ignored); `say` is up to 100 characters with no control character in it (a newline or tab inside `say` skips the entry; at its ends it is trimmed). Whole words only, any case (`raptures` does not touch `enraptured`); the longest spelling wins, then the first entry; punctuation between the words of a spelling stops a match, and punctuation around a word is kept (`raptures,` becomes `Raptors,`). Dictation types `say` as written. Entries with no `say` or `hear`, or with `stop`, `cancel`, `never mind`, `abort` or `halt` in either, are skipped, and a stop, or a mode phrase such as `wake up` or `stop dictating`, is never rewritten (nor is a rewrite made that would form a stop). A `vocabulary` that is not a list counts as one skipped entry. Past 200 entries the rest are skipped. Do not list your `attentionWord` as a `hear` spelling: it would be rewritten and addressed commands would stop working. A launch log line gives the count skipped, never the words. Read at launch; restart to apply changes. `nohands-cli transcribe` and `parse` show the raw text. Details: `docs/superpowers/specs/2026-11-16-nh-56-custom-vocabulary-design.md`.
- **Macros.** `macros` names a sequence you say often; say the name and NoHands runs the steps in order, as if you had said each one, and stops at the first that fails:

  ```json
  "macros": {
    "night game": ["open chrome", "go to streameast.app", "find raptors", "click"]
  }
  ```

  A step is a phrase written as you would say it, without the attention word, and may be a model request ("play the newest video") as well as a command. The name must be the whole utterance (`night game please` is not a match) and, with `attentionWord` set, starts with it (`computer, night game`); in dictation it is typed. Everything runs on one row (`step 2 of 4 · go to …`); saying `stop` ends it at that step. After a command step there is a 500 ms pause so the app can come forward. A model step is an ordinary task, so it reads and sets the follow-up memory. A macro is skipped whole (never half run) when its name is empty, over six words, has `stop`, `cancel`, `never mind`, `abort` or `halt` in it, is a phrase NoHands already understands (`go back`), or repeats another name after case and punctuation are ignored; or when it has no steps, over 20, or a step that is empty, over 200 characters, has a stop word, is a mode or release phrase (`start dictating`, `go to sleep`, `wake up`) or is another macro's name. Past 50 macros the rest are skipped (kept in name order). A `macros` that is not an object counts as one skipped macro. A launch log line gives the count skipped, never the names. The vocabulary fixes the spoken name, not the steps: write the steps spelled right. Read at launch; restart to apply changes. Details: `docs/superpowers/specs/2026-11-16-nh-57-voice-macros-design.md`.
- **Task loop keys.** `maxMediaTaskSteps` replaces `maxTaskSteps` for a request to play or watch. `llmDeadlineMs`: per model call, and per rewrite of the selected text; a task step retries a timeout or a busy server only while the retry can end within 2.5 times it, but a reply cut off at the token limit is asked again on top of that, so a step can take up to about 3.5 times it (see [Tasks](tasks.md#multi-step-tasks)). `settleMs`: the most wait for the screen to settle after an action. `settleQuietMs`: how long the app's Accessibility notifications must stay quiet before the screen is read after an action; `0` turns that off and steps use the older wait (see [Tasks](tasks.md#multi-step-tasks)). `maxObservedElements`: elements sent to the model. The local model uses `localLlmDeadlineMs` (also for its rewrites) and `localMaxObservedElements` instead.
- **Pausing mid-command.** While you speak, NoHands decodes what it has heard so far every 150 to 250 ms (`partialTranscripts`) and shows it on the `listening…` row. How long it waits after you stop depends on what you said:
  - **Short pause (`shortPauseMs`, 200 ms):** a stop phrase, and a complete command that is easy to undo and that no longer command starts with: showing or hiding numbers or the grid, switching mode, moving the pointer or scrolling by an amount you said ("scroll down five"). The pause is measured from the audio level in 16 ms steps; in loud noise it is not used and the waits below apply.
  - **Early close (`earlySilenceMs`, one 256 ms chunk):** any other complete command: clicks by number, keys, tabs, "scroll down" (it may still become "scroll down five"), a macro name, a near miss of a command ("hide grit"), and text deletions the app's undo reverses ("backspace", "delete that", "delete word", "delete the last sentence"). Complete commands of the front app's pack close here too ("new tab" or "duplicate tab" in Chrome, "reply all" in Mail, "new folder" in Finder, "clear scrollback" in Terminal), including ones that press a menu item, unless they close, quit, send, delete or empty the Trash (see below). So does a known site name ("open youtube"; "open google" waits, since "google maps" is a site too). A complete command that only an optional number or argument could follow ("volume up", "play", "skip back", "zoom in", "click", "right click", "double click", "hide") closes here and is then held `mergeWindowCompleteMs` before it acts: "volume up … five" started within that time runs once, as "volume up five" (voice heard again keeps it waiting for the words). Also a command that names something NoHands already knows, when the name is a whole known name and no other known name starts with it: `click <name>` for a button or other element in the last screen read that NoHands still trusts (the read kept after "show numbers" or a click by name, while the app has reported no change and you have not typed, clicked or scrolled, at most 5 s old), `open <app>` for a running or installed app ("open safari" still waits the full second if Safari Technology Preview is installed), `menu <item>` for an item of the front app's menus (submenus included) once a menu command has run in that app, and `switch to the <name> tab` for a tab of the front browser window once a tab command has run in that browser. A name with a word such as close, quit, delete, send, empty or lock in it ("click send"), or one that can't be taken back such as Don't Save, Discard or Log Out, never closes early. When NoHands has no such list at hand, the command waits as below. A pause of about 350 ms or more inside acts on the first part ("click twenty … three" clicks 20). In dictation, only the escape phrases, moves to the start or end of the line or document, and case changes close here ("stop dictating", "command mode", "go to the end of the line", "capitalize that"), so a dictated sentence that starts "command mode" and pauses switches modes; deletes ("scratch that", "delete word"), selections, "go before/after …" and "replace … with …" wait the full silence.
  - **Full silence (`silenceMs`) and the merge window:** destructive commands (close a tab, window or app, quit, Command-Delete, deleting words you name, lock screen, and in an app's pack a key or menu item that closes, quits, sends, deletes or empties the Trash by NoHands' shortcut guard and irreversible-action lists, such as "close window" in Finder, or "press enter" in Messages and Slack, where Return sends), phrases that ask first ("empty trash", "send message" in Mail), open-ended commands (`type …`, `open …`, `go to …`, `search for …`, `click <name>`, `menu …` and named tabs whose name is not known as above, a pack's typing lead such as Slack's "jump to …", `rewrite that …`, `translate that to …`), anything ending on a word like "the", unparsed speech (a request for the model), dictation and sleep. Speech the grammar does not understand is then held `mergeWindowMs` (`mergeWindowUnfinishedMs` if it starts with `spell` or ends on a word like "the"), row `listening…`, later speech appended. A complete command that ends on a command word (`click`, `hide`, `find`, which may be all you say or the start of `click … save`) is held `mergeWindowCompleteMs`; one that ends on a word like "the" (`delete the …`) still waits `mergeWindowUnfinishedMs`, unless the whole phrase is a command ("zoom in" waits `mergeWindowCompleteMs` at most).
  - **End-of-utterance model (`endOfTurnModel`, on):** FluidAudio's Parakeet EOU model listens to each utterance while you speak and marks where it hears you finish: a falling or low pitch, a drawn-out last syllable and a finished phrase, which silence length alone can't tell from a pause. When it has marked the end, a complete command or a request for the model that would wait longer closes at the short pause or the early close, or, if the mark comes after both, as soon as it comes (but only within half a second of the short pause, about 300 ms before the full silence would close it anyway; after a pause inside the utterance, normally only once the last words have had their own short pause or early close). Never a destructive command or one that asks first, a near miss, a stop phrase (already at the short pause), anything ending on a word like "the" or starting with `spell`, stray speech when the attention word is on, and never in dictation or sleep. A command that would have waited the full silence is still held `mergeWindowCompleteMs`, and a request `mergeWindowMs`, so speech that goes on joins it. Measured on synthetic voices only (see the NH-228 PR); real voices hesitate more. Until the model has downloaded and loaded, or if it can't, the waits are by silence only. It only hears the first 4 seconds of an utterance, like the early passes.

  A stop phrase (see Stopping; also "um, stop"; while a task runs or NoHands speaks, also a word that sounds just like one, "Aboard.") is never held or merged: it goes through at once, acts even while an earlier utterance is still on its speaker check, and in command mode it discards the unfinished words before it. While a task runs, a stop phrase stops it as soon as two decodes in a row agree on all the words so far ("stop the" waits for the next decode, since "music" may follow; a pause after it counts as a stop), before you have finished the word's pause; while NoHands is speaking it cuts the speech the same way, and the stop then acts as usual when you finish ("cancel" still hides the numbers). In dictation and when nothing is running the words are not acted on early. Words show while you speak, and the early stop works, for the first 4 seconds of speech; longer speech shows its words when it ends. If speech comes in faster than NoHands can act, the oldest waiting command is dropped and shows `skipped (busy)` on its own row and in the command log; a stop is never dropped. Only if the recognizer itself falls 8 utterances behind is the oldest undecoded utterance dropped (it could be a stop): the HUD says `skipped (busy)`. `partialTranscripts: false` turns off the decoding while you speak, the short pause and the early stop; the early close and the full waits above stay as described. Details: `docs/superpowers/specs/2026-11-08-nh-36-early-grammar-endpointing-design.md`, `docs/superpowers/specs/2026-12-14-nh-205-fast-endpoint-design.md`, `docs/superpowers/specs/2026-12-14-nh-218-known-target-close-design.md`.
- **How the model reads a request.** A one-sentence `intent`, then the actions. `intentEffort` sets how hard Claude thinks; `low` is fastest. `claude-haiku-5-5` at `low` is chosen for cost; for more, set `"intentModel": "claude-opus-5-5"` and `"intentEffort": "medium"`. No server-side fallback on Haiku. Measured on the intent fixtures (NH-39, 3 runs each; [as-built](superpowers/as-built/2026-11-23-nh-39-claude-tier-eval.md)): Haiku `low` passes 81% (main file) and 73% (disfluent) with p50 about 1.1 s; Sonnet `low` 86% and 92% at 1.6 s; Opus `medium` 88% and 92% at 1.9 s. No pair passes everything, so the default stays.

## agent-desktop harness keys

How the harness works is in [Tasks](tasks.md#agent-desktop-harness).

| Key | Default | Meaning |
|---|---|---|
| `desktopHarness` | `auto` | `auto` (agent-desktop when found and Accessibility is granted), `agentDesktop`, `native` |
| `agentDesktopPath` | searched | Absolute path. Search: `/opt/homebrew/bin`, `/usr/local/bin`, `~/.bun/bin`, `~/.volta/bin`, `~/.npm-global/bin`, `~/.local/bin`, every nvm node version, `PATH` |
| `agentDesktopTimeoutMs` | `8000` | Per action |
| `agentDesktopSnapshotMs` | `3000` | Per snapshot |
| `agentDesktopHeadedFallback` | `true` | |
| `agentDesktopTrace` | `false` | When true each task runs in a session whose trace, text fields redacted, is under `~/.agent-desktop/sessions` |

## Local model (no API key)

Ollama on your Mac: nothing leaves the machine; works offline once downloaded.

```bash
scripts/setup-local-model.sh            # picks a model by RAM
scripts/setup-local-model.sh qwen2.5:3b-instruct   # or name one
```

Installs Ollama with Homebrew if needed, starts it, pulls the model, smoke tests; safe to re-run. The menu can also download the model. Ollama from brew starts at login (`brew services`).

- **Default model:** `qwen2.5:7b-instruct` with 12 GB of RAM or more, else `qwen2.5:3b-instruct` (free RAM about 5 GB and 2 GB).
- **Backend:** `intentBackend` is `auto` (Claude when a key is set, else local), `claude`, `local` or `off`; the rewrite commands use the same backend and say `rewrite is off` when it is `off`. The menu's **Model: …** item switches Claude and local with no restart; the Claude row is greyed out until a key is in effect. `auto` and `off` are file-only. Details: `docs/superpowers/specs/2026-11-09-nh-116-backend-toggle-design.md`.
- **Server:** `localModel` and `ollamaURL` (`127.0.0.1`, `localhost` or `::1` over `http` only).
- **If it fails:** `local model not running: start Ollama` or `local model not downloaded: see the NoHands menu`.
