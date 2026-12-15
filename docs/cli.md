# CLI tools

Back to the [README](../README.md).

`nohands-cli` exercises the pieces without the menu-bar app (`swift run nohands-cli <subcommand>`). Subcommands acting on other apps need Accessibility for your terminal and wait a few seconds so you can focus the target.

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
| `speech-bench <dir> [--real-time] [--json <file>] [--user-config] [--partials on\|off] [--scoring on\|off\|shadow] [--margins <t>,<r>] [--scores <file>] [--verbose]` | Scores a speech corpus folder against its `manifest.json`: each file goes through the app's speech path (VAD, partial transcripts and the short pause, early close, recognizer, merge window, stop check, mode machine, grammar; the stop check is scored as if a task were running, near misses of a stop phrase included, which the app does not do yet) and is `correct`, `wrong`, `model` (a command that went to the model), `missed`, `false accept` (a distractor that ran a command or a stop) or `invalid` (the entry's own words don't do what it expects, or its file can't be read; not scored). Prints accuracy, false accepts, share of commands sent to the model, word error rate and end of speech to action p50 and p95, by expectation, family, voice, rate and noise, then endpoint delay (audio time), recognizer compute, real-time factor and merge hold, and for stop files how soon a stop partial would have stopped a running task (`fast stop`). `--partials off` replays the path without partial transcripts (as `partialTranscripts: false`), to compare on the same build. `--scoring` turns acoustic scoring on or off for the run (as `acousticScoring`; `shadow` scores every eligible file but keeps its transcript) and `--margins` sets `acousticMargin` and `acousticRunnerUpMargin`; each file is scored with its manifest `screenNames` as the names on screen and the app names, and as if a task were running, so stop phrases compete on every file. The summary adds how many files were scored and replaced, why the rest kept their words, and the scoring time per file; `--scores` writes each scored file's best candidates and the verdict each would get, one JSON line per file, for calibrating the margins. Writes it all, with every file's result, to `<dir>/speech-bench.json` (or `--json`). Runs as fast as the Mac can unless `--real-time`; uses the default settings unless `--user-config`; the attention word is off. Executes nothing, calls no model, needs no permissions (the speech model downloads on first use). Exits 1 only when it can't run |
| `make-speech-corpus <dir> [--phrases <file>] [--copies N]` | Renders each phrase of `scripts/speech-corpus.json` `N` times (default 2) with `say` (Samantha, Daniel, Karen, Moira, Tessa, Rishi and Fred, the ones installed; 140, 180 and 230 words a minute; clean, or seeded pink noise at 20, 10 or 5 dB) into 16 kHz WAV files and `manifest.json`. Warns about each phrase whose own words don't do what it expects. Usually run through `scripts/make-speech-corpus.sh [dir]` (default `.build/speech-corpus`); the audio is never committed |
| `record-corpus <dir> [--phrases <file>] [--only <expect>]` | Records your voice for each phrase not yet in `<dir>/manifest.json` (Enter starts and stops, `s` skips, `q` quits; a rerun continues) and writes the same manifest, so `speech-bench <dir>` scores your own voice. `--only` takes `command`, `model`, `stop`, `dictation` or `nothing`. Needs microphone permission for your terminal |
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
| `task-bench [file] [--runs N] [--only a,b] [--tag T] [--model ID] [--loop LABEL] [--prices FILE] [--json OUT] [--away] [--replay RECORDING]` / `task-bench --compare a.json b.json` | Runs the scenarios in `scripts/task-bench.json` N times and scores success, false done, wrong stuck, steps, time per phase, tokens and cost. Needs `--away`; touching the keyboard or mouse stops it. `--replay` runs from a recording instead (no model, nothing posted). See [Task bench](#task-bench) |
| `eval <file> [--runs N] [--model ID] [--effort LEVEL]` | Dry run: sends each phrase in the fixture file (e.g. `scripts/intent-eval.json`) to the configured backend `N` times (default 1), prints `PASS` or `FAIL` with the time of each call, then `pass=P/T (%) p50=…ms p95=…ms`, the model and, on Claude, the effort. `--model` and `--effort` override the Claude settings for this run only (the config file is untouched) and are an error on the local backend, and an unknown flag or an `--effort` outside `low` … `max` exits 1; the first 2 calls are left out of the latency figures on the local backend only. Executes nothing; spends API credit with the Claude backend. Exits 0 even when cases fail; 1 for a bad file or `--runs`, or with the backend off |
| `listen` | Microphone to recognition, printing transcripts |
| `claude-check` | One-token request with your key; prints connected, key rejected, model not found, request rejected, rate limited, unavailable, timed out, no network, or no key. The key is never shown. Exit 0 only when connected |
| `desktop-status` | Where agent-desktop was found, version, Accessibility, harness in use |
| `snapshot [app] [--native] [--time]` | Waits 3 s unless you name the app, then prints the task-loop observation: through agent-desktop when it is in use, else (or with `--native`) the native read of the frontmost app, with states, values, how many elements were left out and whether the read finished. `--time` adds each phase's milliseconds and the node, Accessibility call and element counts |

## Task bench

`task-bench` measures whether a change makes tasks faster or more often right. It runs each scenario in `scripts/task-bench.json` (53 of them, across Finder, Safari and pages that need no sign-in, Notes, TextEdit, Calendar, Reminders, System Settings, Mail and Preview) through the real task loop, then judges the result from a fresh look at the screen, the bench's scratch folder and the clipboard, never from what the model said.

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
| `--compare a.json b.json` | Prints, per scenario and overall, `b` minus `a`: success and false-done rate in points, mean seconds, mean steps and mean cost |

To compare two builds: `task-bench --away --runs 3 --loop main --json main.json` on one, the same with `--loop fix --json fix.json` on the other, then `task-bench --compare main.json fix.json`.

**Reading the report.** One row per scenario and one for all runs:

- **pass**: passes over scored runs. A run is not scored when it was stopped, not run or its start state never appeared (`start-failed`); the summary line counts those.
- **success**: the pass rate. A scenario passes when it ended the way it expects (`done`, `stuck` for one that cannot be done, or a question for one that is ambiguous) and its checks held.
- **false done**: the model said done but the check failed, or said done on a task that cannot be done or needed a question. The summary gives it as a share of all done claims.
- **wrong stuck**: the model gave up (stuck or a question) on a task it could do, or got stuck where it should have asked.
- **steps** and **time s**: means over scored runs; time is the task's wall time with its standard deviation across runs.
- **observe s, model s, act s, settle s**: mean time per run in each phase, summed over its steps: reading the screen, the model call (retries included), running the actions, and the whole wait for the screen before each step (reading included). A run that stopped before its first step shows `-`.
- **tokens in/out** and **cost**: mean per run. Cost uses the price table for the model's id (built in, read 2026-12-14, or `--prices`); a model with no price, such as a local one, shows `-`.

The summary line adds the spread of the success rate across run numbers when `--runs` is above 1 (`success per run 70% ± 5% (64% to 76%)`). Exit status: 0 when the bench ran to the end, 2 when it was stopped, 1 for a bad file, flag or recording.

**Writing scenarios.** Each scenario has a `name`, a `goal`, a `start` (`{"app": "TextEdit"}` or `{"url": "https://..."}`), `success` checks, `maxSteps`, and optionally `ready` checks, `expect` (`done`, `stuck`, `ask`), `tags`, `files` written to the scratch folder first (`{"name": "memo.txt", "text": "..."}` or `{"name": "a.pdf", "pdf": "..."}`), `cleanup` (`closeWindow`, which needs an app start; `closeTab`; `escape`; `quitApp`) and `writes` (the goal makes or saves something; it then needs a cleanup). `{scratch}` in a goal or check is the scratch folder's name and `{run}` a number unique to the run. Checks: `windowTitleContains`, `urlMatches`, `elementVisible`, `elementAbsent` (beside an `elementVisible`), `mediaPlaying`, `elementState` (`{"title": "Week", "state": "selected"}`), `elementValue` (`{"title": "Subject", "value": "Bench test"}`; title `*` matches any element, such as a document's text), `fileExists` (a plain file name in the scratch folder), `clipboardEquals` and `appFront`.

