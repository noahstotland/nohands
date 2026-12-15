# NH-210 guard send and delete shortcuts: plan

Spec: [2026-12-14-nh-210-guard-send-delete-shortcuts-design.md](../specs/2026-12-14-nh-210-guard-send-delete-shortcuts-design.md)

Task 0, verification for every task: `swift build --disable-keychain` is clean, then `scripts/test.sh`.

1. **Chord table** (`Sources/NoHandsCore/ShortcutGuard.swift`): `GuardedChord` (`matches`, `applies(in:)`, `menuNamed`), `guardedChords`, `returnSendsApps`, `heldVerb(_:goalWords:app:packs:)`. Test: `ShortcutGuardTests.everyGuardedChordWaitsForItsVerb`, a walk over `guardedChords` (held without the word, allowed by each verb, held after a negation, free outside its apps, held when the app is unknown, menu form).
2. **Hook into the confirmation guard** (`Sources/NoHandsCore/IrreversibleGuard.swift`): `held` gains defaulted `app:` and `packs:`, an internal overload with `ShortcutContext?`, `allows(verbNamed:goalWords:)`, `verbNamed(_:)`. Test: covered by task 1's walk (it calls `held`). `IrreversibleGuardTests`: the command-Return-on-a-text-field row switches to a plain Return.
3. **Return in a compose field** (`IrreversibleGuard.Walk`): focus from a click on a field and from `type_into`; plain Return on a message field presses Send in a chat app, else the nearby guarded button. Test: `ShortcutGuardTests.returnInAComposeFieldPressesItsSendButton` (table).
4. **Pack hook** (`Sources/NoHandsCore/PackSet.swift`): `PackSet.guardedChords` from single-chord confirm phrases that name a verb. `PackFile` calls the internal `held` with no shortcut context. Test: `ShortcutGuardTests.packsAddGuardedChordsButCannotRemoveOne`.
5. **Wiring** (`Sources/NoHandsMac/TaskRunner.swift`, `Sources/NoHandsCore/PackDraft.swift`): pass the front app's bundle ID. Test: build; existing `PackDraftTests`.
6. **Docs** (`docs/tasks.md`, `docs/app-packs.md`). Test: none (prose).
