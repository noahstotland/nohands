# NH-193: Read the screen completely: Plan

Spec: `docs/superpowers/specs/2026-12-14-nh-193-screen-reading-design.md`

0. Verify throughout: `swift build --disable-keychain` clean, `scripts/test.sh` green.
1. Core rules: `Sources/NoHandsCore/WalkPolicy+Elements.swift` (`RawElement`, `ElementRules`, `VisibleArea`, `WalkReport`, `HitOwner`) and `WalkPolicy.exposesWebContent`. Tests: `Tests/NoHandsCoreTests/WalkPolicyTests.swift`, one table each for actionable/probe, naming/keeping, states/values, clipping/covering, web-content detection, hit owner.
2. Ordering and capping: `UIElementInfo.surface`, `ElementSurface`, `LabelAssigner.ordered`, `assign` on top of it. Test: extend `LabelAssignerTests` with a surface-order and cap table.
3. Truncation: `ScreenObservation.leftOut`, `complete`, `truncationNote`; one line in `ClaudeRequestBuilder.userBlocks`. Test: one table in `IntentStepTests` rendering the user message with each combination, and a native-state element line.
4. agent-desktop: `--` and `=` in `DesktopCommand.argv` (update `DesktopCommandTests`); SIGKILL after the grace in `AgentDesktopClient` (test: a script that traps TERM returns within the deadline plus grace).
5. AXQuery walk: batched reads, call counting, clip rect, surfaces, occlusion, press probe, states and values, `WalkReporting`, exposure from the bundle, stamped timeouts, `elementTitle(at:)` hit owner. No unit test (Accessibility); covered by the Core rules it calls.
6. Timeouts in `AXMenuReader`, `BrowserTabReader`, `SystemControl` presses. No unit test.
7. `ScreenObserver`: keep rule, filter before cap, `leftOut`/`complete` for both paths, states and values on native lines, `listNative`. Test: update `ScreenObserverTests` (untitled controls kept; a cap reports `leftOut`; an incomplete walk reports `complete == false`).
8. CLI `snapshot [app] [--native] [--time]`. Manual check only.
9. Docs: `docs/cli.md`, `docs/privacy.md`, `docs/voice-commands.md`.
