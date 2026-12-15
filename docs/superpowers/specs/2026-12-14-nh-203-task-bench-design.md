# NH-203: Add a task benchmark: 50 scenarios scored for success, false done, time per phase and cost

**Date:** 2026-12-14
**Status:** Shipped
**Ticket:** [NH-203](https://github.com/noahstotland/nohands/issues/203)
**Shipped:** in PR #207, with differences: [as-built](../as-built/2026-12-14-nh-203-task-bench.md)

## Goal

Nobody can tell whether a change makes tasks faster or more often right: `nohands-cli scenarios` runs six live goals and prints pass or fail. This change adds `nohands-cli task-bench`: 50 safe scenarios across the apps every Mac has, run N times, scored for success, false done (the model said done and the screen check failed), wrong stuck, steps, wall time, time per phase, tokens and cost, printed as a table and written as JSON, with `--compare` for two reports. A replay mode drives the same task runner from a recorded model and a recorded screen, so the bench is tested end to end with no model and no desktop.

## What gets built

### Core (pure, unit tested)

1. **`NoHandsCore/TaskScenario.swift`** (extended):
   - New checks on `ScenarioCheck`:
     - `elementState(title:state:)`: an element whose title contains `title` (case-insensitive) carries the state token `state` (`checked`, `selected`, `expanded`, … from NH-193);
     - `elementValue(title:value:)`: an element whose title contains `title` has a value containing `value`;
     - `fileExists(name)`: a file of that name is in the bench's scratch folder; the name is a plain file name (no `/`, no `..`);
     - `clipboardEquals(text)`: the clipboard's text equals `text` (whitespace at the ends ignored).
   - `ScenarioEvidence` (observation, the scratch folder's file names, the clipboard text) and `ScenarioCheck.holds(in: ScenarioEvidence)`. A file or clipboard check with no file list or clipboard is false. `holds(in: ScreenObservation)` stays for the `scenarios` command.
   - New scenario fields, all optional in the file so `scripts/task-scenarios.json` still loads: `expect` (`done`, `stuck` or `ask`; default `done`), `tags`, `files` (what the bench writes into the scratch folder first: `{"name": "...", "text": "..."}` or `{"name": "...", "pdf": "..."}`), `cleanup` (`closeWindow`, `closeTab`, `escape`, `quitApp`) and `writes` (the goal makes or saves something).
   - `{scratch}` in goals and check text is replaced with the scratch folder's name, as `{run}` already is.
   - `TaskEnd.asked`: the task stopped to ask the user (a question or an irreversible step's spoken yes). The bench never answers.
   - `ScenarioVerdict.wrongStuck` (`wrong-stuck`) and `TaskScenario.verdict(expect:end:checksHold:)`:

     | expect | end | checks hold | verdict |
     |---|---|---|---|
     | any | stopped | any | stopped |
     | done | done | yes / no | pass / false-done |
     | done | stuck or asked | yes / no | unclaimed / wrong-stuck |
     | done | failed or ignored | yes / no | unclaimed / fail |
     | stuck | stuck | yes / no | pass / fail |
     | stuck | done | any | false-done |
     | ask | asked | yes / no | pass / fail |
     | ask | done | any | false-done |
     | ask | stuck | any | wrong-stuck |
     | stuck or ask | anything else | any | fail |

     `verdict(end:checksHold:)` keeps its meaning (expect `done`), except stuck with failing checks is now `wrong-stuck`.
2. **`NoHandsCore/TaskScenarioSafety.swift`** (new): `ScenarioSafety.problems(_ scenario:) -> [String]`, what can be enforced from the data. `task-bench` refuses to start when any chosen scenario has a problem:
   - a goal never asks to send, buy, order, pay, purchase, subscribe, post, publish, delete, trash, erase, remove, empty, sign in, log in, sign out, log out or share (whole words);
   - a goal that starts in System Settings only opens and looks: it never says turn, switch, enable, disable, change, set, toggle, allow or reset;
   - a scenario that `writes` has a cleanup; one whose goal says save or create names `{scratch}`; a goal that says save, create, make, new, compose or write sets `writes`;
   - a start URL is `https` and its path does not look like a sign-in, account, cart or checkout page;
   - `fileExists` names and `files` names are plain file names.
3. **`NoHandsCore/TaskBench.swift`** (new):
   - `PhaseTimes` (observe, model, act, settle; each total ms over a run's steps, nil when not measured) and `TokenCount` (calls, input, cache read, cache write, output).
   - `BenchRun`: scenario, run number, verdict, end, steps, seconds, phases, tokens, model.
   - `ModelPrice` and `PriceTable`: USD per million tokens for input, output, cache write (5 minute) and cache read, keyed by model id, with the date it was read. The built-in table is the only one in the code (read 2026-12-14): `claude-haiku-5-5` 0.10 / 0.50 / 0.125 / 0.01, `claude-sonnet-5-5` 2 / 10 / 2.50 / 0.10, `claude-opus-5-5` 4 / 20 / 5 / 0.20, `claude-fable-5-2` 8 / 40 / 10 / 0.20. `PriceTable.loading(_:over:)` reads an override file (`{"readOn": "...", "models": {"<id>": {"input":…,"output":…,"cacheWrite":…,"cacheRead":…}}}`) whose models replace or add to the built-in ones. `cost(_:model:)` is nil for a model not in the table (the local model).
   - `Spread` (mean, standard deviation, min, max of a list).
   - `BenchScore` for one scenario and for all: runs, scored runs (not `stopped`, `not-run` or `start-failed`), passes, false-done, wrong-stuck, success rate (pass over scored), false-done rate (false-done over the runs that claimed done), steps and seconds as `Spread`, mean time per phase (over the runs that measured it), mean tokens, mean cost. The overall score adds `perRun`: the spread of the success rate of each run number across all scenarios.
   - `BenchReport` (Codable): format version, date, loop label, model, runs, the price table's date, each scenario's score, the overall score, every run. `table()` is a markdown table plus an overall line; cells are escaped as `ScenarioReport` does.
   - `BenchComparison.table(a:b:)`: per scenario in either report and overall, the change in success rate, false-done rate, mean seconds, mean steps and mean cost (`b` minus `a`); a scenario in one report only is marked `only in a` or `only in b`.
4. **`NoHandsCore/TaskBenchReplay.swift`** (new): `BenchRecording`, decoded from a JSON file: per scenario name, the model's replies in order (each the JSON object the model returns, kept as text so replay decodes it with `IntentDecoder`, the same schema path a live reply takes), optional token counts per reply, the screens in order (app, window title, URL, elements with role, title, value, states), and the clipboard and scratch file names the final check sees. Screen `k` is what the task sees after reply `k` acted (screen 0 before the first reply; the last repeats).

### Mac

5. **`NoHandsMac/BenchReplay.swift`** (new file, additive; the replay doubles must conform to Mac protocols and be reachable from both the CLI and the tests):
   - `ReplayResolver` (`IntentResolving`): returns the recorded replies in order, moving the screen on with each; past the last reply it answers stuck `replay has no more replies`; `takeUsage` returns the recorded counts of the replies used.
   - `ReplayScreen` (`ElementProviding`): the current recorded screen. `activate` and `open` do nothing and say so.
   - Null doubles for everything else the executor can reach: input (posts nothing), overlay, clipboard (reads the recorded clipboard), audio, menus, volume, system, file search and file opening. Replay never posts an event, opens anything or touches the real clipboard.
   - `TaskBenchDriver.attempt(runner:scenario:run:model:judge:stopped:)`: the one place a bench run is driven, live or replayed. It runs the goal, stops the runner when it asks the user (`onPrompt`), maps the outcome to `TaskEnd`, calls `judge` for evidence unless stopped, scores it with `verdict(expect:end:checksHold:)`, and reads steps, tokens and phase times from the runner. Phase times: observe, model, act and settle summed over the run's steps from NH-194's per-step timing (`TaskRunner.stepTimings`); settle includes observe.
   - `TaskBenchDriver.replay(scenarios:recording:config:runs:model:)`: builds a `TaskRunner` on the replay doubles (no sleeps) for each scenario in the recording and returns the runs.

### CLI

6. **`nohands-cli/TaskBenchCommand.swift`** (new) and one `case "task-bench"` line plus usage text in `main.swift`:

   ```
   nohands-cli task-bench [file] [--runs N] [--only a,b] [--tag T] [--model ID] [--loop LABEL]
                          [--prices FILE] [--json OUT] [--away] [--replay RECORDING]
   nohands-cli task-bench --compare a.json b.json
   ```

   - Default file `scripts/task-bench.json`. `--only` and `--tag` choose scenarios. `--model` overrides the Claude model for this run (as `eval --model`). `--loop` is a free label stored in the report, naming the loop build under test, so `--compare` shows which build each file measured. `--json` writes the report.
   - The live bench refuses to start without `--away` ("drives your screen, keyboard and mouse; pass --away to say you are away from the keyboard; touching the keyboard or mouse stops it"), and with any `ScenarioSafety` problem. It needs Accessibility and a model.
   - It watches for the user for the whole bench with `UserTakeoverWatch` (NH-195), whatever `stopOnUserInput` says: the first key, click, scroll or pointer move by the user stops the running task and the bench; the rest are `not-run`, and the report still prints. One input synthesizer is shared by every step and cleanup, so the bench's own events are not taken for the user's.
   - The scratch folder is `~/NoHandsBench-<run>`, made at the start and removed at the end. Before each scenario the bench writes its `files` there and saves the clipboard; after it, it runs the cleanup, restores the clipboard, and quits the start app only if it was not running before the scenario. `closeWindow` presses command-W, but never on the window that was in front when the scenario started (it may be the user's) or on another app's window, and, only if a sheet in the same app then offers `Don't Save` or `Delete`, presses that (the document the scenario made); `closeTab` presses command-W; `escape` presses Escape.
   - Start state and the success check use the `scenarios` command's observer and polling (`Scenarios.swift`, now shared), plus the scratch folder's file names and the clipboard.
   - `--replay` runs the scenarios in the recording through `TaskBenchDriver.replay`: no model, no Accessibility, no `--away`, nothing posted.
   - Exit status: 0 when the bench ran to the end, 2 when the user or Ctrl-C stopped it, 1 for a bad file, flag or recording.
7. **`scripts/task-bench.json`** (new): 50 scenarios, tagged by app and kind: Finder, Safari, Notes, TextEdit, Calendar, Reminders, System Settings (open and look only), Mail (compose, never send), Preview, and pages that need no sign-in (`example.com`, Wikipedia, `httpbin.org` forms); single-step, multi-step, form filling, menus, dialogs, text editing, and scenarios that must end `stuck` or ask. Anything saved goes to the scratch folder. Notes, Calendar and Reminders scenarios only open, look and cancel: their data syncs and could not be put back without deleting.
8. **`scripts/task-bench-replay.json`** (new): a recording for three scenarios of `task-bench.json`: one that passes, one that fails and one false done. The replay test and the PR's proof run it.

## Calls I made

- Replay doubles and the shared driver live in a new file in `NoHandsMac` (`BenchReplay.swift`), outside the ticket's file list: they conform to Mac protocols, and both the CLI (an executable target tests cannot import) and the tests need them. No existing Mac file is edited.
- `--loop` is a label, not a switch: the task loop has no variants to choose from in the code, and the ticket keeps the loop out of scope. Comparing loops means running the bench on two builds with two labels and `--compare`.
- Expected ends are `done`, `stuck` and `ask`. An irreversible step's spoken yes counts as `asked` too; the bench never says yes, so it cannot press one.
- "Wrong stuck" is the model giving up (stuck or a question) on a scenario that expects done while the check fails, and stuck on one that expects a question. `verdict(end:checksHold:)` changes for stuck with failing checks from `fail` to `wrong-stuck`; `scenarios` prints the new word.
- Success rate leaves out `stopped`, `not-run` and `start-failed` runs (those are the bench's, not the model's); the report counts them. False-done rate is over the runs that claimed done.
- Prices come from the Claude API model table as read on 2026-12-14; cache write is 1.25 times input (5 minute cache) and Haiku 5.5's cache read 0.1 times input, as the same source's caching notes say. An override file replaces or adds models.
- The bench's own events are told apart from the user's by sharing one synthesizer for steps and cleanup and watching once for the whole bench, instead of per task with `ActionExecutor.watchingForTakeover`, so a touch between scenarios also stops it.
- Cleanup may press `Don't Save` or `Delete` only on a sheet that appears right after the bench's own command-W in the scenario's app, on a window that was not in front when the scenario started: that discards the unsaved document the scenario made, nothing on disk.
- Live scenario checks cannot be confirmed here (no model, no live desktop). The scenario file is data and is expected to need tuning after the first live run.
- The old `scenarios` command and `scripts/task-scenarios.json` stay as they are.

## Testing

Per `AGENTS.md` § Testing, one table-driven test per rule:

- `TaskScenarioTests`: the new checks on observations and evidence; the verdict table above; the file loader reads the new fields and rejects bad ones (unknown expect, unknown cleanup, a path in a file name).
- `TaskBenchTests`: scoring (success rate, false-done rate, wrong stuck, exclusions, spread over runs), cost from the price table and an override, the comparison table, the safety rules on a table of goals, and the shipped `scripts/task-bench.json` loads, has at least 50 scenarios and no safety problem.
- `TaskBenchReplayTests` (Mac tests): `scripts/task-bench-replay.json` replayed through the real `TaskRunner` gives `pass`, `fail` and `false-done`, with steps and tokens; a question ends `asked` and running out of replies ends stuck.

Manual, not run here: the live bench (`nohands-cli task-bench --away --runs 3 --json bench.json`) needs a model key, Accessibility and a Mac nobody is using.
