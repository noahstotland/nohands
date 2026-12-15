# NH-213: Replay a task done before without the model, checking each step: Plan

Spec: [2026-12-14-nh-213-replay-routes-design.md](../specs/2026-12-14-nh-213-replay-routes-design.md). Branch
`feat/nh-213-replay-routes`. Verification after every task: `swift build --disable-keychain` clean; after tasks 2, 3
and 4 also `scripts/test.sh`. Tests follow `AGENTS.md` § Testing: one table per rule, test lines not above feature lines.

## Task 1: the saved form (NoHandsCore)

- `Sources/NoHandsCore/CompiledRoute.swift` (new): `RouteTarget`, `RouteCheck`, `RouteAction`, `CompiledStep`,
  `RouteStart`, `CompiledRoute`, `validated()`, `RouteFill`.
- `Sources/NoHandsCore/RouteMemory.swift`: `Route.compiled`, decode validates it.
- Test: in task 2's table file (round trip, bad compiled parts dropped).

## Task 2: compile, match, replay (NoHandsCore)

- `Sources/NoHandsCore/RouteCompiler.swift` (new): `RouteScreens`, `RouteCompiler.compile`.
- `Sources/NoHandsCore/RouteMatcher.swift` (new): `RouteMatch`, `RouteMatcher.values`, `RouteMatcher.match`.
- `Sources/NoHandsCore/RouteReplay.swift` (new): `ReplayMove`, `RouteReplay.next`, `failed`, `succeeded`.
- Test: `Tests/NoHandsCoreTests/RouteReplayTests.swift`: one table each for compiling, matching, the replay machine and
  the failure decision plus file validation.

## Task 3: run a route in the task loop (NoHandsMac)

- `Sources/NoHandsMac/TaskRunner+Replay.swift` (new): `routeToReplay`, `runReplay`, failure bookkeeping.
- `Sources/NoHandsMac/TaskRunner.swift`: state (`stepScreens`, `routeSteps`, carried failures), the hook before the
  first model call, `markScreenChange` keeps screens, `saveRoute` compiles.
- `Sources/NoHandsMac/TaskRunner+Conversation.swift`: start step and History on the first turn.
- `Sources/NoHandsCore/AppConfig.swift`: `routeReplay`.
- Test: `Tests/NoHandsMacTests/TaskRunnerTests.swift`: a table of scripted runs (full replay, hand-over with History
  and failure count, drop at the second failure, saved route is compiled) and one test that a replayed guarded click
  still asks.

## Task 4: benchmark, docs, close out

- `Sources/NoHandsCore/TaskBench.swift`: `BenchRun.routeSteps`; `Sources/NoHandsMac/BenchReplay.swift` fills it.
- `docs/tasks.md`, `docs/privacy.md`, `docs/configuration.md`.
- Full `scripts/test.sh`; merge `origin/main`; PR with the live replay listed as not run.
