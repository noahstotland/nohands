# NH-206 plan: run a task as one conversation with tools, screenshots and streaming

**Spec:** [2026-12-14-nh-206-conversation-loop-design.md](../specs/2026-12-14-nh-206-conversation-loop-design.md)
**Ticket:** [NH-206](https://github.com/noahstotland/nohands/issues/206)

Task 0 (verification, after every task): `swift build --disable-keychain` is clean and `scripts/test.sh` passes.

1. **Config keys (core).** `Sources/NoHandsCore/AppConfig.swift`: `taskLoop`, `taskScreenshots`, `conversationScreenshotsEnabled`; `TaskLoop` in `Sources/NoHandsCore/LoopChooser.swift`. Test: rows in `Tests/NoHandsCoreTests/AppConfigTests.swift` (defaults, unknown value, non-bool).
2. **Loop choice and fallback (core).** `LoopChooser.swift`: `LoopChooser.useConversation`, `ConversationFallback.classify`, `ConversationPicture.withheld`. Test: `Tests/NoHandsCoreTests/LoopChooserTests.swift` (one table each).
3. **Expected outcome and call decoding (core).** `Sources/NoHandsCore/ExpectedOutcome.swift`; `ConversationCall` in `Sources/NoHandsCore/ConversationTools.swift`; `IntentDecoder.action(from:)` becomes internal. Test: `Tests/NoHandsCoreTests/ConversationCallTests.swift` (decode table, check table).
4. **Tools and prompt (core).** `ConversationTools.definitions`, `ConversationPrompt.system(for:)`. Test: covered by task 5's request table (tool names, flags) and a row that every prompt marker is found.
5. **Requests (core).** `Sources/NoHandsCore/ConversationRequest.swift`: `Conversation`, `ConversationRequestBuilder`, `ConversationTurns`, `ToolResult`. Test: `Tests/NoHandsCoreTests/ConversationRequestTests.swift` (cache markers, tools, append-only, pictures, answer marker).
6. **Stream decoder (core).** `Sources/NoHandsCore/ConversationStream.swift`: `ConversationStream`, `ToolCall`, `StreamEvent`, `TurnEnd`. Test: `Tests/NoHandsCoreTests/ConversationStreamTests.swift` (recorded streams table).
7. **Transport (mac).** `IntentHTTP.lines`, `ConversationTransport`, `IntentResolving.conversation`, `ClaudeIntentResolver` conformance. Test: build; the loop tests use a fake transport (a live stream needs the API).
8. **Screenshots (mac).** `ScreenshotProvider.swift`: `capture(badges:maxSide:)`, `secureInputActive()`, secure-input refusal. Test: build (needs Screen Recording; manual check).
9. **Shared act method (mac).** `TaskRunner.swift`: move the guard-and-execute block into `act(...)`, nested-safe `runCancellable`, members the new file needs lose `private`, the conversation provider and ledger, the chooser call in `run`. Test: the existing `TaskRunnerTests` keep passing.
10. **The loop (mac).** `Sources/NoHandsMac/TaskRunner+Conversation.swift`. Test: `Tests/NoHandsMacTests/ConversationLoopTests.swift` (three-step run, guard rejection, fallback and session count, stop).
11. **Menu (app).** `AppDelegate.swift`: the screenshots line and the Screen Recording item. Test: none (menu copy, per AGENTS.md).
12. **Docs.** `docs/privacy.md`, `docs/tasks.md`, `docs/configuration.md`.
