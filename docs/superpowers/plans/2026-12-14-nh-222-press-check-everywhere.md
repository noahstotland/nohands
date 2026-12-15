# NH-222 apply the press check everywhere: plan

Spec: [2026-12-14-nh-222-press-check-everywhere-design.md](../specs/2026-12-14-nh-222-press-check-everywhere-design.md)

Task 0, verification for every task: `swift build --disable-keychain` is clean, then `scripts/test.sh`.

1. **Subrole and tab on listed elements** (`Sources/NoHandsCore/LabelAssigner.swift`, `DesktopSnapshot.swift`, `Sources/NoHandsMac/AXQuery.swift`): `UIElementInfo.subrole` / `inTab`, `AXQuery.batchRaw` and `AXQuery.subrole`, `Walker.Context.inTab`, `DesktopSnapshot.parse` subrole and `inTab`. Test: a `DesktopSnapshotTests` row (subrole present, null, absent; inside a tab).
2. **One verdict** (`Sources/NoHandsCore/PointClickGuard.swift`): `HitElement.subroleKnown`, `HitElement(_:)`, `plain`, the plain-name `kind`, the window-button names, settling and the unknown rule in `verdict`, the text-entry exemption, `probe(for:)`, `hits(known:at:hitTest:)`. Test: `PointClickGuardTests.everyRouteToAWindowButtonGetsTheSameVerdict`.
3. **Press targets** (`Sources/NoHandsCore/IrreversibleGuard.swift`): `PressRoute`, `pressRoute`, `PressTarget`, `pressTargets`, `pressPoints` on top of it. Test: `PointClickGuardTests.pressTargetsFindEveryPress`; `pressPointsFollowTheStepsPointer` still passes.
4. **Before the batch** (`Sources/NoHandsMac/TaskRunner.swift`): `pointVerdict` judges `pressTargets` through `PointClickGuard.hits`. Test: existing `ConversationLoopTests` and `TaskRunnerTests` pass.
5. **At press time** (`Sources/NoHandsMac/ActionExecutor.swift`, `ActionExecutor+Harness.swift`, `Tests/NoHandsMacTests/Fakes.swift`): `pressRefusal(_:at:pointLike:)` on every label, name, AXPress, ref and drag route; `pressAt` for the click fallbacks; the check before agent-desktop `check`/`toggle`/`expand`; a move while held. Test: `ActionExecutorHarnessTests.everyClickFallbackRunsThePressCheck`.
6. **Trusted host** (`Sources/NoHandsCore/RouteCompiler.swift`): `canonicalHost`, `trustedHost(..., outside:)`, both call sites. Test: `RouteReplayTests.onlyAWholeHostTheGoalNamesOutsideTheSlotsIsTrusted`.
7. **Docs** (`docs/tasks.md`). Test: none (prose).
