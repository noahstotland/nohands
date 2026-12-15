# NH-204: Use the kept screen read for show numbers and name lookups in command mode: Plan

Spec: [2026-12-14-nh-204-kept-read-commands-design.md](../specs/2026-12-14-nh-204-kept-read-commands-design.md). Branch
`feat/nh-204-kept-read-commands`. Verification after every task: `swift build --disable-keychain` clean; after tasks 1, 2
and 3 also `scripts/test.sh`. Tests follow `AGENTS.md` § Testing: one table per rule, test lines not above feature lines.

## Task 1: core rules (NoHandsCore)

- `Sources/NoHandsCore/KeptRead.swift`: `KeptRead.stamp`, `mayServe`, `stands(after:)`, `mustReadAgain`, as in the
  spec. `mayServe` calls `NoticeLog.mayReuse`; no change to `NoticeSettle.swift`.
- Test: `Tests/NoHandsCoreTests/KeptReadTests.swift`, three tables (stamp and serve; actions that leave it standing;
  click choices that read again).

## Task 2: the executor's kept read (NoHandsMac)

- `ActionExecutor.swift`: `watcher` init parameter and stored `keptRead`; `freshElements()` stamps, walks and keeps;
  `execute` drops after actions that do not stand; `releaseHeldButton` / `releaseAll` drop; `.showLabels` and the
  `.element` click use `lookupElements()`; the click resolves and rechecks once, and on a kept read that
  `mustReadAgain` walks fresh and resolves again before acting.
- `ActionExecutor+KeptRead.swift` (new): `lookupElements()`, the drop helper and the click-check helper.
- `ActionExecutor+Harness.swift`: `resolve(.named)` drops the kept read before its walk.
- Test: `Tests/NoHandsMacTests/ActionExecutorTests.swift`: one table (kept read used, then walked again after a notice,
  an app switch, a non-standing action; no watcher always walks) and one test (an unconfirmed kept click walks again and
  clicks on the fresh read).

## Task 3: follow the frontmost app (NoHandsMac, NoHands)

- `ScreenWatcher.swift`: `followInBackground()`, the once-reported background start in `followFrontmost()`, and
  `FrontmostFollower` (activation observer, 100 ms coalescing, `isEnabled`).
- `AppDelegate.swift`: `watcher: ScreenWatcher.shared` on the pipeline's executor; one follower enabled while the
  pipeline runs, unpaused, in command mode (kept in step from `refresh()`).
- No unit test: AppKit glue and live subscriptions (AGENTS.md § Testing). Existing `TaskRunnerTests` and
  `ScreenObserverTests` must keep passing.

## Task 4: docs and close out

- `docs/voice-commands.md`: the `show numbers` / `click <name>` timing note.
- Full `scripts/test.sh`; merge `origin/main`; PR with manual checks (timing in a browser and a native app) listed as
  not run.
