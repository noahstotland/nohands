# NH-213: Replay a task done before without the model, checking each step

**Date:** 2026-12-14
**Status:** Shipped
**Ticket:** [NH-213](https://github.com/noahstotland/nohands/issues/213)
**Shipped:** in PR #215, with differences: [as-built](../as-built/2026-12-14-nh-213-replay-routes.md)

## Goal

Route memory (NH-46) saves the steps of a finished task and shows them to the model as a hint on a similar goal, but
the model still plans every step, so the tenth run of a task costs as much as the first. This ticket saves a finished,
confirmed task also as a **compiled route**: steps that code can run again on its own, each with how to find its target
by meaning and the screen check that held after it when the task was recorded. A later request that matches the saved
goal (up to its variable parts) and starts on the same app or site runs those steps without asking the model. Each step
goes through the same guards and the same executor as a model step. On the first target that is not found, or the first
check that fails, the task hands over to the normal loop from the current screen, with the replayed steps in its
History. A route that fails twice in a row is dropped.

A wrong replay is worse than a model call: matching is exact (outside the slots), a target must resolve to exactly the
element it was, and anything a route cannot express is simply not compiled.

## What gets built

### Core: `Sources/NoHandsCore/CompiledRoute.swift` (new)

The saved form, all `Codable`, closed sets only:

- `RouteTarget { role, title, index, count }`: an element found again by meaning. `role` as read (compared without an
  `AX` prefix, any case), `title` (may hold slot markers `{0}`), and its position `index` among the `count` elements on
  that screen with the same role and title. Never a label number or a screen position.
- `RouteCheck { kind, text, role? }` with `kind` one of `app` (front app is), `url` (the page's host and path start with
  `text`), `title` (window title contains), `appeared` / `gone` (an element with this role and title is / is not on
  screen), `focusedValue` (the focused field's value contains; only ever a slot), `mediaPlaying`.
- `RouteAction { kind, target?, slot?, text?, key?, button?, count?, direction?, amount?, ms?, site?, surface?, exact?,
  on? }` with `kind` one of `click`, `typeText`, `typeInto`, `setValue`, `pressKey`, `openURL`, `openApp`, `search`,
  `searchSite`, `findOnPage`, `menuItem`, `scroll`, `wait`, `waitForMedia`, `focus`, `setChecked`, `setExpanded`,
  `scrollTo`, `clearField`, `selectOption`, `clickIn`. Every action that types or searches holds only `slot` (an index),
  never text. `openURL` holds a URL template whose query values or path segments that came from the goal are slots.
- `CompiledStep { intent, actions, check }`, `RouteStart { app, host? }`, and
  `CompiledRoute { pattern, slots, start, steps, done, failures }`. `pattern` is the goal's normalized words with each
  slot as `{i}`; `slots` is how many. `done` is the finish line.
- `CompiledRoute.validated() -> CompiledRoute?`: the file is untrusted, so on load every field is checked against its
  kind and cut to its limit: 1 to 15 steps, at most 8 actions a step, at most 4 slots each used once in the pattern and
  never next to another slot, every slot index in range, URL templates `http`/`https` with a host, `searchSite` sites
  from `SiteSearch.siteNames`, `wait` at most 10 s, scroll at most 50, click count 1 to 3, target `index < count <= 50`,
  `failures` 0 or 1. Anything else drops the compiled part (the hint route stays).
- `RouteFill`: filling `{i}` markers with spoken values (URL values percent-encoded).

`Route` (in `RouteMemory.swift`) gets an optional `compiled: CompiledRoute?`. The file keeps version 1, its location,
modes, the 50-route cap and the `forget routes` commands; an older file without `compiled` decodes as before, and
`RouteMemory.decode` runs `validated()` on each compiled part.

### Core: `Sources/NoHandsCore/RouteCompiler.swift` (new)

`RouteCompiler.compile(goal:history:screens:start:) -> CompiledRoute?`, where `screens[i]` is the screen step `i` acted
on and the screen its settle left (`RouteScreens { before, after }`). Nil (nothing compiled, the hint route is still
saved) when:

- fewer than 2 or more than 15 steps acted, a step that acted failed, or a step asked the user a question;
- an acting step has no recorded before and after screen;
- an action is outside the closed set (a point, a grid cell, a tab number, a label shown as a badge, a drag, a read);
- a target has no title, or a click by name names nothing on that screen;
- **typed text is not a slot**: every typed, set, searched or found text must equal (after the grammar's normalization:
  lower case, `.,!?` dropped, split on spaces) a run of words in the goal; that run becomes a slot. Spans that overlap
  or touch are ambiguous: not compiled;
- a step has no check.

Each step's check is taken from its before and after screens, first that applies: media started playing; the front app
changed; the page's host or path changed (`url`, the path cut before its first segment holding a digit); the next step's
target appeared; the window title changed (and holds no digit); an element appeared; an element went away; the focused
field now holds a slot. Element and title checks skip titles with digits (counts and times change). Slot values in
titles, checks and URLs are replaced by their markers, so the file holds no typed text. The intents are scrubbed with
`RouteMemory.intent` as the hint route's are.

### Core: `Sources/NoHandsCore/RouteMatcher.swift` (new)

`RouteMatcher.values(goal:pattern:) -> [String]?`: the goal's words must equal the pattern outside the slots, each slot
taking one or more words; nil unless there is exactly one way to match. The values keep the words as spoken (`.,!?`
dropped). `RouteMatcher.match(goal:app:url:maxSteps:in:) -> RouteMatch?`: the newest route whose compiled part matches,
has fewer steps than the task's step cap, and starts where the task starts: the same front app, and the same host when
it was recorded on a page. The start is not checked when the route's first action sets its own place (`openURL`,
`openApp`, `searchSite`). No approximate matching.

### Core: `Sources/NoHandsCore/RouteReplay.swift` (new)

`RouteReplay`, a pure state machine like `PlanEngine`: `next(_ observation) -> ReplayMove`, one of `.step(IntentStep)`
(the next step's actions, each target bound to the element number that matches uniquely on this screen), `.look` (wait
once and read the screen again: a check not met yet, or a target not there yet), `.finish(String)`, or
`.handOver(String)` (fixed words: `route step n did not reach its check`, `route step n found no unique target`).
`RouteReplay.failed(_ route) -> Route?` (one more failure, or nil: drop it at the second) and
`RouteReplay.succeeded(_ route) -> Route` (failures back to 0) are the replay decisions.

### Mac: `Sources/NoHandsMac/TaskRunner+Replay.swift` (new) and hooks

- `TaskRunner.run` tries a route after the first screen read and before the first model call (conversation, plan or
  classic loop): `RouteMatcher.match` on the in-memory routes, only with `routeReplay` on, routes kept, and not a
  follow-up. A match runs `runReplay`.
- `runReplay` runs each step through the shared `act(...)` (`ElementNames`, `ShortcutGuard`, `TabGuard`,
  `MenuBarGuard`, `IrreversibleGuard` with its spoken yes and re-read, the press guard, focus and click rechecks in the
  executor, takeover via `cancel()`), with the current goal. Each step is recorded in History with its targets, shown on
  the row and the corner panel as `route: <intent>`, timed (`modelMs` 0) and settled as a model step is. A failed step,
  a target not found or a check not met ends the replay: the failure goes on the last History step and the task goes on
  in the normal loop from the current screen at the next step number. A media goal whose replay ends paused hands over
  too. All steps passing ends the task `done` with the route's finish line.
- `runConversation` takes the step to start from and sends the History it has on its first turn (today it starts at
  step 1 with none). After a hand-over no plan is asked for, as after a conversation fallback.
- A hand-over counts one failure on the route (saved through `RouteStoring.save`); the second in a row removes it. A
  full replay sets the count back to 0. A task that finishes `done` after a hand-over saves its route as usual (compiled
  from the whole run, replayed steps included), carrying the failure count unless the route was just dropped.
- The screens for compiling: `markScreenChange(from:to:)`, which every loop calls after a step's settle, also keeps the
  two screens for that History step while routes are on. `saveRoute()` compiles and attaches the compiled part.
- `TaskRunner.routeSteps: Int?` (nil when the task did not run from a route, else how many steps it replayed) and log
  lines `task: route replay of n steps`, `task: route replayed n of m steps, done` and `task: route handed over after
  n of m steps (<reason>)` (no goals, no titles).

### Benchmark and config

- `BenchRun.routeSteps: Int?` (additive; old result files decode), filled by `BenchReplay.attempt` from the runner.
- `AppConfig.routeReplay: Bool = true` (lenient decode like `routeMemory`). Off, routes are saved and hinted as before
  but never replayed. `routeMemory` off turns both off.

### Docs

`docs/tasks.md` (route memory and replay), `docs/privacy.md` (what a compiled route stores), `docs/configuration.md`
(`routeReplay`).

## Calls I made

- The compiled route lives inside the existing `Route` entry in `routes.json` (optional field, version 1 kept), so the
  file, its modes, the cap and `forget that route` / `forget all routes` keep working with no migration.
- Ancestor titles are not available in the observation, so a target is found by role, title and its position among
  same-role, same-title elements on the screen; the count must match too, so a list that grew hands over instead of
  guessing.
- A check failing or a target missing gets one more look (1 s) before handing over, as the plan engine does; the look
  is not a step.
- A route with a question step is not compiled: the answer shaped later steps and cannot be replayed.
- The start state is the front app, plus the host when recorded on a page; it is skipped when the first action opens
  its own place.
- After a hand-over the finished task's route replaces the old one (same goal and site) and keeps its failure count, so
  "two failures in a row" still holds; a different goal (other slot values) adds a route and the newest matching route
  wins.
- A full replay ends `done` without a confirm call: the route was confirmed when it was recorded, and its last check
  just held.
- "Task log" is the unified log (`PipelineLog`) and the corner panel / command log trail (via the `route:` prefix on the
  step's intent). `VoicePipeline.swift` (another ticket's file) is not touched.
- `BenchReplay.swift` gets a one-line additive edit so the benchmark records `routeSteps`; the bench replay keeps route
  memory off, so the field reads nil there and is set on live runs.

## Testing

Core (table tests, `Tests/NoHandsCoreTests/RouteReplayTests.swift`):

- compiling a finished task: slots found from typed and searched text and URL queries, the file holding no typed text,
  checks picked from the screens, and each reason a route is not compiled;
- matching: applies or not, with slot values; ambiguous and approximate goals do not match; start state;
- the replay machine: binds targets uniquely, looks once, hands over on a missing target or failed check, finishes;
- failures: the second failure in a row drops the route, success resets it; the file round-trip validates and drops
  bad compiled parts.

Mac (scripted runs with the existing fakes, `Tests/NoHandsMacTests/TaskRunnerTests.swift`):

- a matching route runs with no model call and ends done, `routeSteps` set; a failed check hands over to the model with
  the replayed steps as History and counts a failure, and the second failure drops the route;
- a replayed click on a guarded button the new goal does not name still asks for a spoken yes.

Not run here (no model, no Accessibility): a live replay of a recorded task in a real app.
