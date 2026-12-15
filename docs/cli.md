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
| `speech-bench <dir> [--real-time] [--json <file>] [--user-config] [--partials on\|off] [--verbose]` | Scores a speech corpus folder against its `manifest.json`: each file goes through the app's speech path (VAD, partial transcripts and the short pause, early close, recognizer, merge window, stop check, mode machine, grammar) and is `correct`, `wrong`, `model` (a command that went to the model), `missed`, `false accept` (a distractor that ran a command or a stop) or `invalid` (the entry's own words don't do what it expects, or its file can't be read; not scored). Prints accuracy, false accepts, share of commands sent to the model, word error rate and end of speech to action p50 and p95, by expectation, family, voice, rate and noise, then endpoint delay (audio time), recognizer compute, real-time factor and merge hold, and for stop files how soon a stop partial would have stopped a running task (`fast stop`). `--partials off` replays the path without partial transcripts (as `partialTranscripts: false`), to compare on the same build. Writes it all, with every file's result, to `<dir>/speech-bench.json` (or `--json`). Runs as fast as the Mac can unless `--real-time`; uses the default settings unless `--user-config`; the attention word is off. Executes nothing, calls no model, needs no permissions (the speech model downloads on first use). Exits 1 only when it can't run |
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
| `observe` | Prints what the task loop sends the model: title, URL, `Media:` line, numbered elements |
| `resolve "<text>"` | Dry run: sends text and labels to the backend, prints the step (`intent`, `status`, actions); spends API credit |
| `task "<goal>"` | Waits 3 s, runs the goal as a task for real, printing each step and, after step 1, a `harness:` line (`agent-desktop`, or `native (fallback: …)`). Ctrl-C stops it, a second quits (130); exits 2 when stuck, failed or stopped |
| `scenarios [file] [--only name]` | Waits 3 s, runs each goal in `scripts/task-scenarios.json` for real, scored against a fresh screen check: `pass`, `false-done`, `unclaimed`, `fail`, `stopped`, `start-failed`, `not-run`. Exits 0 only when all pass, 2 otherwise (1 for a bad file or name). Takes over screen, mouse and keyboard. Ctrl-C stops; a second quits (130). Details: `docs/superpowers/specs/2026-11-09-nh-49-task-scenarios-design.md` |
| `eval <file> [--runs N] [--model ID] [--effort LEVEL]` | Dry run: sends each phrase in the fixture file (e.g. `scripts/intent-eval.json`) to the configured backend `N` times (default 1), prints `PASS` or `FAIL` with the time of each call, then `pass=P/T (%) p50=…ms p95=…ms`, the model and, on Claude, the effort. `--model` and `--effort` override the Claude settings for this run only (the config file is untouched) and are an error on the local backend, and an unknown flag or an `--effort` outside `low` … `max` exits 1; the first 2 calls are left out of the latency figures on the local backend only. Executes nothing; spends API credit with the Claude backend. Exits 0 even when cases fail; 1 for a bad file or `--runs`, or with the backend off |
| `listen` | Microphone to recognition, printing transcripts |
| `claude-check` | One-token request with your key; prints connected, key rejected, model not found, request rejected, rate limited, unavailable, timed out, no network, or no key. The key is never shown. Exit 0 only when connected |
| `desktop-status` | Where agent-desktop was found, version, Accessibility, harness in use |
| `snapshot [app] [--native] [--time]` | Waits 3 s unless you name the app, then prints the task-loop observation: through agent-desktop when it is in use, else (or with `--native`) the native read of the frontmost app, with states, values, how many elements were left out and whether the read finished. `--time` adds each phase's milliseconds and the node, Accessibility call and element counts |
