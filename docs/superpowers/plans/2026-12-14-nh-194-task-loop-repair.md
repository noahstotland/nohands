# NH-194 Task loop repair: Plan

**Spec:** [2026-12-14-nh-194-task-loop-repair-design.md](../specs/2026-12-14-nh-194-task-loop-repair-design.md)
**Ticket:** [NH-194](https://github.com/noahstotland/nohands/issues/194)

Task 0 (verify, after every task): `swift build --disable-keychain` clean, then `scripts/test.sh`.

1. **Core rules.**
   - Add `Sources/NoHandsCore/TaskLoopRules.swift`: `RetryPolicy` (`Failure`, `isTransient`, `retryAfter(_:)`, `delay(...)`) and `DoneCheck.verdict`.
   - Add `StepTiming` to `TaskTrail.swift`.
   - Change `RepeatDetector.record` in `TaskGuards.swift` to return `Loop?`, so it also catches alternation.
   - Tests: `Tests/NoHandsCoreTests/TaskLoopRulesTests.swift` (retry classes, budget, cap, retry-after, jitter bounds; done verdicts); `TaskGuardsTests` (alternation rows).
2. **Decoder.**
   - `IntentDecodeError.rejected(intent:reason:)` and `.truncated`.
   - Strict `step(fromPayloadText:)`. Fixture-friendly `actions(fromPayloadText:)`. Truncation checks in `step(fromResponse:)` and `step(fromOllamaResponse:)`.
   - Tests: a table in `IntentTests.swift`. Update the existing tests that assumed dropped actions and a default status.
3. **History lines.**
   - `TargetName` and `ActionSummary.described` in `ActionSummary+History.swift`.
   - `StepRecord.targets`, `screenChanged` and `claimedDone` (`IntentStep.swift`, additive).
   - `historyLine`, plus the alternation and confirm notes, in `ClaudeRequestBuilder.swift`.
   - Tests: `ActionSummaryTests` (a described table) and `IntentStepTests` (history line table).
4. **Config.**
   - `confirmDone` in `AppConfig.swift` (lenient bool, default on).
   - Test: add rows to the existing AppConfig defaults and parse test.
5. **Resolver.**
   - `IntentResolving.takeRetryAfter()`.
   - `ClaudeIntentResolver` keeps `retry-after` and retries a truncated reply once at 4096 tokens.
   - Tests: `ClaudeIntentResolverTests` with `StubProtocol`.
6. **Task loop** (`TaskRunner.swift`):
   - the retry loop with injected `random`
   - bad-reply handling
   - targets, and `screenChanged` after each settle
   - the confirm-done flow with the extra call at the cap
   - `routeAllowed`
   - the `Loop` messages
   - `stepTimings` and the log line

   Tests in `TaskRunnerTests` for each rule (the spec § Testing list). Existing tests whose `done` steps carry actions are set to `confirmDone = false` where they test something else.
7. **Docs.** `docs/tasks.md` (Ending, a new Errors and retries section, Route memory) and `docs/configuration.md` (`confirmDone`).
