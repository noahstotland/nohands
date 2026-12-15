# NH-227 early start, steering and pausing: plan

Spec: [2026-12-14-nh-227-early-start-steering-design.md](../specs/2026-12-14-nh-227-early-start-steering-design.md)

Task 0, verification for every task: `swift build --disable-keychain` is clean, then `scripts/test.sh`.

1. **Config keys** (`Sources/NoHandsCore/AppConfig.swift`): `earlyStart`, `takeoverPauseSeconds`. Test: `AppConfigTests.earlyStartAndTakeoverPauseKeys`.
2. **Pure rules** (`Sources/NoHandsCore/EarlyStart.swift`, `Steering.swift`, new): `EarlyStart.shouldPrepare`, `Steering.classify`, `Steering.words`, `TaskPause.isResume`. Tests: `EarlyStartTests.partialsThatPrepareATask`, `SteeringTests.whatAnUtteranceDoesToARunningTask`.
3. **Request pieces** (`Sources/NoHandsCore/ConversationRequest.swift`): `ConversationTurns.userWords`, `resumed`, `first(_:note:)`, `ConversationRequestBuilder.warmUpBody()`. Test: `ConversationRequestTests.theWarmUpIsTheTurnsPrefixWithNoOutputAndNoWords`.
4. **Stop wiring** (`Sources/NoHandsMac/MergeBuffer.swift`, `VoicePipeline.swift`): `MergeBuffer.set(busy:)`, busy-aware stop checks, `syncBusy`, the stop lane `stopReleased`, speaker gate stop class. Tests: `VoicePipelineTests.aNearMissStopStopsOnlyARunningTask`, `aStopPassesWhileAnEarlierUtteranceWaitsOnTheSpeakerCheck`.
5. **Steering and pausing in the loop** (`Sources/NoHandsMac/TaskRunner.swift`, `TaskRunner+Conversation.swift`): `steer`, `takeOver`, `acceptsSteering`, `AnswerKind.resume`, the interrupted reply, the turn-boundary words and pause. Tests: `ConversationLoopTests.aCorrectionSpokenAtStepTwoChangesStepThree`, `takeoverPausesAndContinueResumesWithAFreshRead`.
6. **Pipeline routing** (`Sources/NoHandsMac/VoicePipeline.swift`, `VoicePipeline+Takeover.swift`): steering and resume in `busy(_:)`, `watchingTask`. Test: the loop tests above; existing takeover tests pass.
7. **Early start** (`TaskRunner.swift`, `ClaudeIntentResolver+Conversation.swift`, `VoicePipeline.swift`): `prepare`, `dropPrepared`, the reuse in `run`, `warmUp(body:)`, the call in `partialHeard`, the drop in `process` and `stop`. Test: `VoicePipelineTests.aPreparedStartIsDroppedForCommandsAndDictationAndUsedByATask`.
8. **Outline** (`Sources/NoHandsMac/OverlayController+Outline.swift`, `TaskRunner.swift`): `TargetOutlining`, the call in `act`. Test: none (overlay drawing; manual check).
9. **Docs** (`docs/tasks.md`, `docs/using-nohands.md`, `docs/privacy.md`, `docs/configuration.md`, `docs/voice-commands.md`). Test: none (prose).
