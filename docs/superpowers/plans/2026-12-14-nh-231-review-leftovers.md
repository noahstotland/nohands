# NH-231 review leftovers: plan

Spec: [2026-12-14-nh-231-review-leftovers-design.md](../specs/2026-12-14-nh-231-review-leftovers-design.md)

Task 0, verification for every task: `swift build --disable-keychain` is clean, then `scripts/test.sh`.

1. **Flaky test** (`Tests/NoHandsMacTests/ASRLoopTests.swift`): helper `released(_:within:)` that waits until `MergeBuffer.isHolding` is false; `drive` and `abandonedSpeechClears…` use it instead of sleeps; `settleMs` removed. Test: every `ASRLoopTests` test passes; no `Task.sleep` left in the file.
2. **Busy when spoken** (`Sources/NoHandsMac/VoicePipeline.swift`): `Job.busy`, set from `busyFlag` in `emit`; `handle(transcript:trace:busy:)`; one busy value for `ownVoiceHeard`, `voiceGateDrops` and `process`'s near-miss check. Test: `VoicePipelineTests.aNearMissStopStopsARunningTaskAndIsNoStopWhenIdle` as a table over running, speaking, ended-while-queued and idle.
3. **One `stopping` row** (`VoicePipeline.swift`, `handledByStopLane`): the absorbed released stop clears the row `handle` took instead of marking it `stopping`. Test: `aStopPassesWhileAnEarlierUtteranceWaitsOnTheSpeakerCheck` over both orders.
4. **`window` action rule** (`Sources/NoHandsCore/PointClickGuard.swift`, call in `Sources/NoHandsMac/TaskRunner.swift` `act`): `windowActionBlocked`. Test: `PointClickGuardTests.windowActionsNeedTheirButtonsWords`.
5. **Own-voice retry and bounded read** (`Sources/NoHandsMac/VoiceGate.swift`, `VoicePrintStore.swift`, `Sources/NoHandsCore/VoicePrint.swift`): attempt counter in `warmOwnVoice`; `readRegularFile(limit:)`; `VoicePrint.maxBytes`. Test: `VoiceGateTests.aFailedOwnVoiceSampleIsTriedAgainOnTheNextLine`.
6. **CLI usage** (`Sources/nohands-cli/main.swift`): the speech-bench flags. Test: none (usage text); compared with `docs/cli.md`.
7. **Docs** (`docs/tasks.md`): the `window` rule. Test: none (prose).
8. **Load proof**: `scripts/test.sh` 20 times in a row while a `swift build` of a scratch copy runs; count in the PR.
