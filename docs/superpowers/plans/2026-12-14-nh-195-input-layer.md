# NH-195 plan: input layer follows the layout, the focus and the user

**Spec:** [2026-12-14-nh-195-input-layer-design.md](../specs/2026-12-14-nh-195-input-layer-design.md)
**Ticket:** [NH-195](https://github.com/noahstotland/nohands/issues/195)

Task 0 (verification, after every task): `swift build --disable-keychain` is clean and `scripts/test.sh` passes.

1. **Key layout (core).** `Sources/NoHandsCore/KeyLayout.swift`: `Key.character`, `KeyLayout`, `KeyStroke`, `KeyLayout.ansi`. Test: `Tests/NoHandsCoreTests/KeyLayoutTests.swift` (one table: ANSI, AZERTY, Dvorak, Dvorak-QWERTY-command, keypad duplicate, keys with no character).
2. **Takeover decision (core).** `Sources/NoHandsCore/UserTakeover.swift`: `InputKind`, `OwnInput`, `TakeoverSample`, `TakeoverReason`, `UserTakeover.detect`. Test: `Tests/NoHandsCoreTests/UserTakeoverTests.swift` (one table).
3. **Focus, click, scroll and glide rules (core).** `Sources/NoHandsCore/InputChecks.swift`: `FocusSnapshot`, `FocusCheck`, `ElementRecheck`, `ClickCheck`, `ScrollAim`, `PointerGlide`. Test: `Tests/NoHandsCoreTests/InputChecksTests.swift` (one table per rule).
4. **Config keys.** `Sources/NoHandsCore/AppConfig.swift`: `pointerGlideMs`, `stopOnUserInput`. Test: rows in `Tests/NoHandsCoreTests/AppConfigTests.swift`.
5. **Layout in the synthesizer.** `Sources/NoHandsMac/InputSynthesizer+Layout.swift` (`KeyLayoutStore`), `InputSynthesizer.swift` uses it for every key code. Test: build only (needs a live layout; manual check).
6. **Own-input log, glide and visible click.** `InputSynthesizer.swift`: `ownInput()`, `glide(to:durationMs:)`, `visibleClick(...)` with protocol defaults. Test: existing executor tests keep passing with the fakes (defaults).
7. **AX rechecks.** `Sources/NoHandsMac/AXActions.swift`: `focusSnapshot()`, `recheck(_:screens:)`, `pressElement(_:)`; `ElementProviding` requirements with defaults in `ActionExecutor.swift`. Test: build only (needs Accessibility; manual check).
8. **Executor.** `ActionExecutor.swift`: focus aim and checks, pieces for `typeText`, click recheck and choice, ring and glide, scroll aim. Test: one case in `Tests/NoHandsMacTests/ActionExecutorTests.swift` (typing stops between pieces when the front app changes), fakes extended in `Fakes.swift`.
9. **Ring.** `OverlayController.swift`: `markClick(at:)`; `OverlayPresenting.markClick` default no-op. Test: none (layout, per AGENTS.md).
10. **Takeover watch and wiring.** `Sources/NoHandsMac/UserTakeover.swift` (`HardwareInputReading`, `HIDInputReader`, `UserTakeoverWatch`), `ActionExecutor.watchingForTakeover`, `AppDelegate` passes `HIDInputReader()`, one call site in `VoicePipeline.runTask`. Test: existing pipeline tests keep passing (no reader injected).
11. **Docs.** `docs/configuration.md` (two keys), `docs/using-nohands.md` (takeover, layout, focus, pointer), `docs/tasks.md` if it describes stopping a task.
