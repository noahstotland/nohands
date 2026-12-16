# CLI tools

Back to the [README](../README.md).

`nohands-cli` exercises the pieces without the menu-bar app. From source, run `swift run nohands-cli <subcommand>`. The downloaded app carries it too, at `/Applications/NoHands.app/Contents/MacOS/nohands-cli`; to type just `nohands-cli`, link it onto your PATH once:

```bash
sudo ln -s /Applications/NoHands.app/Contents/MacOS/nohands-cli /usr/local/bin/nohands-cli
```
 Subcommands acting on other apps need Accessibility for your terminal and wait a few seconds so you can focus the target.

| Subcommand | Does |
|---|---|
| `type "<text>"` | Waits 2 s, then types |
| `key "<chord>"` | Presses a chord, e.g. `"command shift s"` |
| `click-at <x> <y>` | Clicks at screen coordinates |
| `move <x> <y>` | Moves the pointer |
| `transcribe <wav>` | Transcribes a file, prints timings |
| `vad-test <wav>` | Prints voice-activity events |
| `endpoint-test <wav>…` | Replays files through VAD, early close and recognizer; prints early and full text and timing |
| `bench <dir>` | Dry-run latency benchmark over each `.wav`: p50 and p95 per stage; no model backend. Phrases: `Tests/Fixtures/audio/README.md` |
| `speech-bench <dir> [--real-time] [--json <file>] [--user-config] [--partials on\|off] [--end-of-turn on\|off\|measure] [--scoring on\|off\|shadow] [--margins <t>,<r>] [--scores <file>] [--verbose] [--enroll <voice> [--system-voice <voice>] [--phrases <file>]]` | Scores a speech corpus folder against its `manifest.json`: each file goes through the app's speech path (VAD, partial transcripts and the short pause, early close, recognizer, merge window, stop check, mode machine, grammar; the stop check is scored as if a task were running, near misses of a stop phrase included, as the app does while busy) and is `correct`, `wrong`, `model` (a command that went to the model), `missed`, `false accept` (a distractor that ran a command or a stop) or `invalid` (the entry's own words don't do what it expects, or its file can't be read; not scored). Prints accuracy, false accepts, share of commands sent to the model, word error rate and end of speech to action p50 and p95, by expectation, family, voice, rate and noise, then endpoint delay (audio time), recognizer compute, real-time factor and merge hold, and for stop files how soon a stop partial would have stopped a running task (`fast stop`), then cut-offs (a close acted on before the end of speech, or the words released in more than one piece) and the correct commands whose endpoint was 1000 ms or more. `--partials off` replays the path without partial transcripts (as `partialTranscripts: false`), to compare on the same build. `--end-of-turn` overrides `endOfTurnModel`: `on` loads the end-of-utterance model and uses it as the app does, `off` leaves it out, and `measure` leaves it out of the replay; with `on` or `measure` the model is also fed each file alone and a table by expectation shows how many files it marked the end in, how many of those before the true end of speech, and the time it would save against that run's close (against the silence rule alone with `measure`); with `on` it also prints the model's time on the audio loop. Each pack phrase is replayed with its manifest `app` as the front app. A manifest entry's optional `known` (`elements`, `apps`, `menus`, `tabs`: lists of names) is what NoHands would have at hand when the phrase is said, so a command that names one whole known name closes at the early close as in the app; without it the command waits as when nothing is known. `--scoring` turns acoustic scoring on or off for the run (as `acousticScoring`; `shadow` scores every eligible file but keeps its transcript) and `--margins` sets `acousticMargin` and `acousticRunnerUpMargin`; each file is scored with its manifest `screenNames` as the names on screen and the app names, and as if a task were running, so stop phrases compete on every file. The summary adds how many files were scored and replaced, why the rest kept their words, and the scoring time per file; `--scores` writes each scored file's best candidates and the verdict each would get, one JSON line per file, for calibrating the margins. Writes it all, with every file's result, to `<dir>/speech-bench.json` (or `--json`). Runs as fast as the Mac can unless `--real-time`; uses the default settings unless `--user-config`; the attention word is off. Executes nothing, calls no model, needs no permissions (the speech model, and the end-of-utterance model unless `--end-of-turn off`, download on first use). Exits 1 only when it can't run. `--enroll <voice>` adds the speaker check: it enrolls that `say` voice from the enrollment phrases, scores every file against it (files in that voice are the enrolled set, the other voices the second-speaker set), and renders the phrases marked `"self": true` in `--phrases` (default `scripts/speech-corpus.json`) in `--system-voice` (default Samantha) as NoHands' own speech; it prints, by speech length, how many files were acted on with verification off and on (enrolled-voice reject rate, other-voice accept rate), the self lines acted on with no check, the text check and text plus sound, and score percentiles, and writes every file's scores to `<dir>/speaker-bench.json`. Synthetic voices are easier to tell apart than people. Files recorded by a person (`record-corpus`, voice `own`) are reported apart: a `source` table (real voice against synthetic), then for the real voice (and for the synthetic voices when both are in the folder) accuracy by expectation with a `short (1-2 words)` row for the one- and two-word commands and stops, and for the real voice a table of each short command by its words. The JSON has the same under `bySource` (`real voice`, `synthetic`: `overall`, `byExpect`, `shortCommands`, `shortByPhrase`) |
| `make-speech-corpus <dir> [--phrases <file>] [--copies N]` | Renders each phrase of `scripts/speech-corpus.json` `N` times (default 2) with `say` (Samantha, Daniel, Karen, Moira, Tessa, Rishi and Fred, the ones installed; 140, 180 and 230 words a minute; clean, or seeded pink noise at 20, 10 or 5 dB) into 16 kHz WAV files and `manifest.json` (a phrase's `known` and `screenNames` names are copied to its files). Warns about each phrase whose own words don't do what it expects. Usually run through `scripts/make-speech-corpus.sh [dir]` (default `.build/speech-corpus`); the audio is never committed |
| `record-corpus <dir> [--phrases <file>] [--only <expect>\|short] [--redo "<phrase>"]…` | Records your voice for each phrase not yet in `<dir>/manifest.json` (Enter starts and stops; `r` records the last phrase again, `s` skips, `q` quits; a rerun continues) and writes the same manifest with voice `own`, so `speech-bench <dir>` scores your own voice apart from the synthetic ones. `--only` takes `command`, `model`, `stop`, `dictation`, `nothing`, or `short` (the one- and two-word commands and stops, 115 of the 257 phrases). `--redo` records the named phrase again whether or not it is recorded (repeat it for several); a new take replaces the old file. The recordings are 16 kHz WAV files in `<dir>` only, kept until you delete the folder. Needs microphone permission for your terminal |
| `corrections [--file <path>] [--json <out>]` | Replays the corrections log (`~/.config/nohands/corrections.json`, kept only with `correctionLog` on; see [Privacy](privacy.md)) as a text regression set: each pair's heard words go through your `vocabulary` and the grammar and are `fixed` (they now do what the meant words do), `misread` (they still do something else) or `model` (the meant words go to the model, so text alone can't judge). `--json` writes the pairs with their verdicts (file mode 600). Text only, no audio; sends nothing |
| `corrections clear [--file <path>]` | Deletes the corrections log |
| `enroll [--files <wav>...] [--out <file>]` | Records you reading five phrases (Enter before each, 4 s each) or reads the WAV files, and saves your voice print to `~/.config/nohands/voiceprint.json` (192 numbers, no audio; folder 700, file 600). NoHands reads it at launch and from then on acts only on your voice, except a stop. Needs microphone permission for your terminal without `--files`; the first run downloads the speaker model (28 MB). `--out` writes another file |
| `enroll --delete [--out <file>]` | Deletes the voice print: every voice is acted on again from the next launch (the menu's **Delete Voice Print** applies at once) |
| `enroll --score <wav>... [--out <file>]` | Prints each file's score against the voice print, its speech length and the embedding time, to tune `speakerThreshold` |
| `elements` | Lists the frontmost app's actionable elements |
| `click "<name>"` | Clicks the named element |
| `grid` | Shows the 10×8 grid, zooms into cell 35 |
| `labels` | Shows numbered badges |
| `parse "<text>" [--app <bundle id>]` | Dry run: the grammar's actions (with ` (asks first)` after them when the phrase waits for a spoken yes), "no match -> LLM", or "rejected: ...". `--app` puts that app in front, so its built-in or installed pack applies |
| `pack add <file>` | Checks a pack file, shows its summary (apps, every phrase with what it does, sites and apps it opens, phrases it replaces or loses to an earlier pack), and installs only if you answer `y` or `yes` at `Install? [y/N]`. No `--yes`. Exits 1 if declined or invalid. See [App packs](app-packs.md) |
| `pack list` | Installed packs: id, version, on or off, phrase count, shadowed or invalid note |
| `pack remove <id>` | Removes an installed pack, no prompt |
| `pack builtin <id>` | Prints a built-in pack (`terminal`, `vs-code`, `mail`, `messages`, `safari`, `finder` or `chrome`; an unknown id lists them) as a pack file, as a template |
| `pack new [--app <name or bundle id>] [--out <file>]` | Reads the app's top-level menu items (the app in front after 3 s, or a running app by name or bundle ID) and writes a draft pack file, listing the items it left out and why. Never overwrites a file and never installs; edit it, then `pack add`. Needs Accessibility. See [App packs](app-packs.md) |
| `pack search [words]` | Fetches the pack registry's signed list and prints each pack whose id, name or description contains all the words (all packs with no words): id, version, name, apps, and `installed` or `update to <version>`. Reaches the network, only because you ran it. See [App packs](app-packs.md#get-packs-from-a-registry) |
| `pack install <id>` | Fetches that pack from the registry, checks it, shows its summary and installs only if you answer `y` or `yes` at `Install? [y/N]`. No `--yes`. If the pack is already installed it tells you to use `pack update` |
| `pack update [<id>]` | For the named pack, or each installed pack, with a newer registry version: fetches it, shows what changed and updates only on `y` or `yes` at `Update? [y/N]`. Prints `all packs are up to date` when there is nothing to do |
| `registry keygen <path>` | For registry publishers: writes a new signing key to `<path>` (mode 600, refuses an existing file) and prints the public key and its key id. No network. See [Publish a registry](app-packs.md#publish-a-registry) |
| `registry sign <index.json> --key <path> [--packs <dir>]` | For registry publishers: checks the index, and with `--packs` each pack file in `<dir>` against its hash and the pack rules, then prints the signed file. Refuses to sign if a file is wrong. No network |
| `menu "<words>"` / `menu --list` | After 2 s (3 s for `--list`) presses the frontmost app's named menu item, or lists them |
| `run "<phrase>"...` | Executes grammar phrases in order; a phrase that asks first (`empty trash`) is refused with `asks first: not run from the CLI` |
| `observe` | Prints what the task loop sends the model: title, URL, `Media:` line, numbered elements (with Claude, task steps also send a picture of the focused window, which this does not show) |
| `resolve "<text>"` | Dry run: sends text and labels to the backend, prints the step (`intent`, `status`, actions); spends API credit |
| `task "<goal>"` | Waits 3 s, runs the goal as a task for real, printing each step and, after step 1, a `harness:` line (`agent-desktop`, or `native (fallback: …)`). Ctrl-C stops it, a second quits (130); exits 2 when stuck, failed or stopped |
| `scenarios [file] [--only name]` | Waits 3 s, runs each goal in `scripts/task-scenarios.json` for real, scored against a fresh screen check: `pass`, `false-done`, `wrong-stuck` (it ended stuck and the check failed), `unclaimed`, `fail`, `stopped`, `start-failed`, `not-run`. Exits 0 only when all pass, 2 otherwise (1 for a bad file or name). Takes over screen, mouse and keyboard. Ctrl-C stops; a second quits (130). Details: `docs/superpowers/specs/2026-11-09-nh-49-task-scenarios-design.md` |
| `task-bench [file] [--runs N] [--only a,b] [--tag T] [--model ID] [--loop LABEL] [--prices FILE] [--json OUT] [--away] [--replay RECORDING] [--sinks FILE]` / `task-bench --check` / `task-bench --compare a.json b.json` | Runs the scenarios in `scripts/task-bench.json` N times and scores success, false done, wrong stuck, steps, time per phase, tokens and cost. Needs `--away`; touching the keyboard or mouse stops it. `--replay` runs from a recording instead (no model, nothing posted). `--check` only loads the file, runs the safety rules and says which scenarios can run yet. See [Task bench](#task-bench) |
| `eval <file> [--runs N] [--model ID] [--effort LEVEL] [--backend local\|claude] [--no-rubric]` | Dry run of a fixture file on the configured backend, or the one `--backend` names, `N` times per case (default 1). The file says what it holds: a bare array is intent fixtures (`scripts/intent-eval.json`), `{"kind": "router", "cases": [...]}` is router fixtures (`scripts/router-eval.json`) and `{"kind": "compose", ...}` is writer fixtures (`scripts/compose-eval.json`); see [Router and writer fixtures](#router-and-writer-fixtures). Prints `PASS` or `FAIL` with the time of each call, a pass count per tag when the cases have tags, then `pass=P/T (%) p50=…ms p95=…ms`, the model and, on Claude, the effort. `--model` picks the model for this run only (the config file is untouched): the Claude model, or the Ollama model on the local backend, so a bake-off can sweep models. `--effort` sets the Claude effort and is an error on the local backend; an unknown flag or an `--effort` outside `low` … `max` exits 1. The first 2 calls are left out of the latency figures on the local backend only. A case with `"misread": {"reading": "app", "name": "the website channel"}` (`app`, `address`, `element` or `tab`) is sent as a task sends a name the grammar did not find: with the `Note:` line, and with the elements that share a word with the name first, so label numbers in `accept` count from them. Executes nothing; spends API credit with the Claude backend. Exits 0 even when cases fail; 1 for a bad file or `--runs`, or with the backend off |
| `listen` | Microphone to recognition, printing transcripts |
| `claude-check` | One-token request with your key; prints connected, key rejected, model not found, request rejected, rate limited, unavailable, timed out, no network, or no key. The key is never shown. Exit 0 only when connected |
| `desktop-status` | Where agent-desktop was found, version, Accessibility, harness in use |
| `snapshot [app] [--native] [--time]` | Waits 3 s unless you name the app, then prints the task-loop observation: through agent-desktop when it is in use, else (or with `--native`) the native read of the frontmost app, with states, values, how many elements were left out and whether the read finished. `--time` adds each phase's milliseconds and the node, Accessibility call and element counts |

## Router and writer fixtures

These score the skills layer of the agent parity plan before it is built: the router that picks one skill (or a grammar command, `write_only`, `not_supported`, `ignore`) and the writer that turns reported speech into a message. The skills, their fields and consequence classes are `SkillCatalog` in `Sources/NoHandsCore/Skills.swift`; the router prompt and schema are `RouterPrompt` (`Router.swift`); the writing rule is `ComposeContract.rule` (`Compose.swift`); the judge is `TextRubric`.

A router case gives what was said, the app in front, the near grammar commands the code would offer (`candidates`), and the acceptable answers, written like the model's own answer:

```json
{"say": "reply to emily that I am disappointed with her approach", "app": "Messages",
 "accept": [{"route": "skill", "skill": "messages.send",
             "fields": {"recipient": "emily", "body": "I am disappointed with her approach", "wording": "reported"}}],
 "tags": ["messages", "reference"]}
```

A field given as a string, or a list of strings, must be there and match one of them after normalizing (case, punctuation, contractions, a leading "that"); `null` means the field must be absent (a recipient the user did not name); a field left out is not checked. A command must match the candidate. `not_supported` and `ignore` are scored on the route alone.

A compose case gives the request, the recipient, the thread before it (`me` is the user) and what code checks: each `must` entry appears (a list is met by any of its phrases), no `must_not` phrase appears, and the message is no longer than `max_words` (default twice the request's words, at least 15). A message that passes those is then judged by the rubric call, through the same backend, on three fixed criteria: addressed to the recipient, nothing invented, length. `--no-rubric` skips the judge. The latency figures are the writer's call only.

## Task bench

`task-bench` measures whether a change makes tasks faster or more often right. It runs each scenario in `scripts/task-bench.json` (53 GUI scenarios across Finder, Safari and pages that need no sign-in, Notes, TextEdit, Calendar, Reminders, System Settings, Mail and Preview, and 28 assistant scenarios, see [Assistant scenarios](#assistant-scenarios)) through the real task loop, then judges the result from a fresh look at the screen, the bench's scratch folder and the clipboard, never from what the model said.

**Before you run it.** It drives your screen, keyboard and mouse for a long time and needs Accessibility, a model (Claude or local) and, for the Mail scenarios, a Mail account. It refuses to start without `--away`, which says you are away from the keyboard. It watches for you the whole time: the first key press, click, scroll or pointer move by you stops the running task and the bench, the rest are reported `not-run`, and it exits 2. Ctrl-C does the same; a second Ctrl-C quits at once. With Claude, live runs use the loop `taskLoop` picks (the conversation loop by default), and each step also sends a picture of the focused window, including your Notes, Calendar, Reminders and Mail (see [Privacy](privacy.md)); set `"taskScreenshots": false` to run the bench without pictures. `--loop` is only a label for the report.

**What it touches.** Every scenario is safe to run on your own Mac, and the bench refuses a file that breaks the rules it can check: no goal sends, buys, deletes, trashes, signs in or shares anything, and no goal says a word (such as "submit" or "sending") that would count as your yes to an irreversible button, so any such press stops the run as `asked`; System Settings is only opened and looked at; Notes, Calendar and Reminders are only searched and browsed (their data syncs); Mail messages are composed and never sent. Anything a scenario saves goes in a scratch folder, `~/NoHandsBench-<number>`, made at the start and moved to the Trash at the end. Web scenarios open in Safari. After each scenario the bench puts back only what the scenario opened: it closes a window of the scenario's app that was not there before the task (and, if that window's own save sheet then appears, discards the scenario's document there), closes a tab showing the scenario's pages, presses Escape in the scenario's app, quits an app it started, and restores your clipboard, every item and type (not after you take over, and never a password manager's concealed item). The model acts on what is in front, so close your own unsaved documents and drafts in TextEdit and Mail before you start.

**Choosing and comparing.**

| Flag | Does |
|---|---|
| `--runs N` | Runs each scenario N times (1 to 100; default 1). More runs show how much results vary |
| `--only a,b` / `--tag T` | Runs only the named scenarios, or those with a tag (`finder`, `web`, `form`, `stuck`, `ask`, …) |
| `--model ID` | Uses this Claude model for this run only (as `eval --model`); with `--replay`, only the model the cost is priced at |
| `--loop LABEL` | A name for the build under test (a branch or commit), stored in the report so `--compare` shows which build each report measured |
| `--prices FILE` | Prices to use over the built-in table: `{"readOn": "2027-01-01", "models": {"<id>": {"input": 4, "output": 20, "cacheWrite": 5, "cacheRead": 0.2}}}` (USD per million tokens) |
| `--json OUT` | Also writes the report as JSON |
| `--replay RECORDING` | Runs the scenarios in a recording (`scripts/task-bench-replay.json`) from its recorded model replies and screens, through the classic task loop: no model, no Accessibility, no `--away`, nothing typed or clicked. Tests the bench itself |
| `--check` | Loads the file, runs the safety rules on the chosen scenarios and prints, for each, `runnable`, `not runnable yet, needs …` or `UNSAFE: …`. Needs no `--away` and no Accessibility, and runs nothing. Exits 1 when a scenario is unsafe |
| `--sinks FILE` | The assistant scenarios' sink settings (default `~/.config/nohands/bench-sinks.json`); see [Assistant scenarios](#assistant-scenarios) |
| `--compare a.json b.json` | Prints, per scenario and overall, `b` minus `a`: success and false-done rate in points, mean seconds, mean steps and mean cost |

To compare two builds: `task-bench --away --runs 3 --loop main --json main.json` on one, the same with `--loop fix --json fix.json` on the other, then `task-bench --compare main.json fix.json`.

**Reading the report.** One row per scenario and one for all runs:

- **pass**: passes over scored runs. A run is not scored when it was stopped, not run or its start state never appeared (`start-failed`), or when the scenario needs a capability that has not shipped (`not-runnable`, never started); the summary line counts those.
- **success**: the pass rate. A scenario passes when it ended the way it expects (`done`, `stuck` for one that cannot be done, or a question for one that is ambiguous) and its checks held.
- **false done**: the model said done but the check failed, or said done on a task that cannot be done or needed a question. The summary gives it as a share of all done claims.
- **wrong stuck**: the model gave up (stuck or a question) on a task it could do, or got stuck where it should have asked.
- **steps** and **time s**: means over scored runs; time is the task's wall time with its standard deviation across runs.
- **observe s, model s, act s, settle s**: mean time per run in each phase, summed over its steps: reading the screen, the model call (retries included), running the actions, and the whole wait for the screen before each step (reading included). A run that stopped before its first step shows `-`.
- **tokens in/out** and **cost**: mean per run. Cost uses the price table for the model's id (built in, read 2026-12-14, or `--prices`); a model with no price, such as a local one, shows `-`.

The summary line adds the spread of the success rate across run numbers when `--runs` is above 1 (`success per run 70% ± 5% (64% to 76%)`). Exit status: 0 when the bench ran to the end, 2 when it was stopped, 1 for a bad file, flag or recording.

**Writing scenarios.** Each scenario has a `name`, a `goal`, a `start` (`{"app": "TextEdit"}` or `{"url": "https://..."}`), `success` checks, `maxSteps`, and optionally `ready` checks, `expect` (`done`, `stuck`, `ask`), `tags`, `files` written to the scratch folder first (`{"name": "memo.txt", "text": "..."}` or `{"name": "a.pdf", "pdf": "..."}`), `cleanup` (`closeWindow`, which needs an app start; `closeTab`; `escape`; `quitApp`) and `writes` (the goal makes or saves something; it then needs a cleanup). `{scratch}` in a goal or check is the scratch folder's name and `{run}` a number unique to the run. Checks: `windowTitleContains`, `urlMatches`, `elementVisible`, `elementAbsent` (beside an `elementVisible`), `mediaPlaying`, `elementState` (`{"title": "Week", "state": "selected"}`), `elementValue` (`{"title": "Subject", "value": "Bench test"}`; title `*` matches any element, such as a document's text), `fileExists` (a plain file name in the scratch folder), `clipboardEquals` and `appFront`.

### Assistant scenarios

The scenarios tagged `assistant` are the acceptance target for the agent parity plan's Milestone 1: write a message for the user (`compose`), answer from a thread or a page (`answer`), carry something from one app to another (`cross-app`), and show how to do a step (`teach`). The first is the plan's reference request, "open messages and reply to emily that I am disappointed with her approach". Each has an `assistant` block:

```json
"assistant": {
  "kind": "compose",
  "needs": ["messages.read_thread", "messages.send", "writer", "draftCard"],
  "sink": {"messages": "self"},
  "result": {"from": "sink", "to": "self", "recipient": "Emily",
             "thread": [{"speaker": "Emily", "text": "..."}, {"speaker": "me", "text": "..."}],
             "must": [["your approach"]], "mustNot": ["her approach"], "maxWords": 20, "rubric": true}
}
```

- **needs**: skill names from `SkillCatalog` (`Sources/NoHandsCore/Skills.swift`) and features: `writer`, `draftCard`, `answerPanel`, `teach`, `chains`, and the sink readers `read:messages`, `read:mail-drafts`, `read:calendar`, `read:reminders`, `read:notes` (a result read from the sink needs its reader without naming it). A scenario that needs anything not in `AssistantBench.shipped` (`Sources/NoHandsCore/AssistantScenario.swift`) is reported `not-runnable` and never started. Today that is all of them.
- **sink**: where the scenario's output lands. Only these are allowed: `{"messages": "self"}` (a thread to your own address), `{"mail": "draft"}` (an unsent draft), `{"calendar": "scratch"}`, `{"reminders": "scratch"}`, `{"notes": "scratch"}`, or `"none"`. The bench refuses any other sink, a skill that deletes or pays, any skill that sends except a message to your own address, `shortcuts.run` and `app.quit`, and a writing skill whose sink does not match. While a scenario runs, each skill call is checked again with its resolved names (`AssistantSpec.refusal`): a message or a thread read goes only to your own address, and Calendar, Reminders and Notes only touch the scratch calendar, list and folder.
- **result**: how the result is judged, never from what the model says. `from` is `sink` (exactly one new item, read back by the sink's reader: a message to your own address, a draft still unsent, an item in the scratch container; `to`, `title` and `attachment` check it), `panel` (the text the answer or teach panel shows) or `screen` (the `success` checks alone). The text then passes the writer fixtures' checks (`must`, `mustNot`, `maxWords`), and with `rubric` the same judge call `eval` uses, on three fixed criteria: addressed to the recipient, nothing invented, length. `thread` is the conversation the text answers, given to the judge.

`{calendar}`, `{list}` and `{notes}` in a goal become your scratch calendar, list and folder names. People in the scenarios are made up: Emily Benchley and Sam Benchley.

**One-time setup on your Mac** (needed only once a scenario is runnable):

1. Write `~/.config/nohands/bench-sinks.json` (or pass `--sinks FILE`). Only `ownAddress` is required; each scratch name defaults to `NoHands Bench` and must contain "bench":

   ```json
   {"ownAddress": "you@icloud.com", "scratchCalendar": "NoHands Bench", "scratchList": "NoHands Bench", "scratchNotesFolder": "NoHands Bench"}
   ```

2. In Contacts, add **Emily Benchley** with your own iMessage address only, and **Sam Benchley** with `sam.benchley@example.com` (only ever used in unsent drafts). If you have a real contact named Emily, "reply to emily" may ask which one; the bench never answers, and the gate refuses a send to anyone but you.
3. In Messages, open a conversation with your own address and type the lines listed in the scenarios' `thread` (they show as yours; the answers are judged on the facts, not who said them).
4. Make a calendar, a Reminders list and a Notes folder with the scratch names, and add the reminders `bench buy stamps` and `bench call the plumber` to that list.
5. Mail needs an account; drafts stay in Drafts. Delete the bench's drafts, events, reminders and notes yourself when you want; the bench never deletes anything.

