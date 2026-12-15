# NH-205 plan: partial transcripts, endpoint by command, instant stop

**Spec:** [2026-12-14-nh-205-fast-endpoint-design.md](../specs/2026-12-14-nh-205-fast-endpoint-design.md)
**Ticket:** [NH-205](https://github.com/noahstotland/nohands/issues/205)

Task 0 (verification, after every task): `swift build --disable-keychain` is clean and `scripts/test.sh` passes.

1. **Baseline bench.** `scripts/make-speech-corpus.sh`, then `speech-bench` with the `main` binary; keep the output
   for the PR. Test: none (measurement).
2. **Endpoint policy (core).** `Sources/NoHandsCore/EndpointPolicy.swift`: `EndpointWait`, `EndpointPolicy.wait`,
   `isEasyToUndo`, `isDestructive`, `extends`. Test: `Tests/NoHandsCoreTests/EndpointPolicyTests.swift` (one table:
   partial, mode, attention word → wait).
3. **Stabilizer, stop fast path, cadence (core).** `Sources/NoHandsCore/PartialStabilizer.swift`:
   `PartialTranscript`, `PartialStabilizer`, `StopFastPath`, `PartialCadence`. Test:
   `Tests/NoHandsCoreTests/PartialStabilizerTests.swift` (one table per rule).
4. **Pause tracker (core).** `Sources/NoHandsCore/PauseTracker.swift`. Test: `Tests/NoHandsCoreTests/PauseTrackerTests.swift`.
5. **Queue policy (core).** `Sources/NoHandsCore/BoundedQueue.swift`. Test: `Tests/NoHandsCoreTests/BoundedQueueTests.swift`
   (a stop survives a full queue).
6. **Config keys and ledger.** `AppConfig.partialTranscripts`, `AppConfig.shortPauseMs`; `EarlyCloseLedger` voice
   from the next chunk boundary. Test: rows in `AppConfigTests.swift`, one row in `EarlyEndpointTests.swift`.
7. **Merge buffer on the policy.** `Sources/NoHandsMac/MergeBuffer.swift`: `wait` closure, `pauseTranscript`,
   `partial`, `wantsEarlyPass` in dictation. Test: `Tests/NoHandsMacTests/MergeBufferTests.swift` early-rule table.
8. **Front end and queues.** `Sources/NoHandsMac/PartialTranscripts.swift` (`SpeechFrontEnd`, `PipelineQueue`),
   `MicrophoneCapture(chunkSize:)`. Test: build; covered through the ASR loop and bench.
9. **ASR loop and pipeline.** `VoicePipeline.swift`: `ASRJob.Kind.partial/.pause`, `runASR` partial handling and
   `onPartial`, `start` on the front end and queues, `partialHeard` (fast stop), drop reporting, HUD partial. Test:
   `ASRLoopTests.swift` (pause job table), `VoicePipelineTests.swift` (stop partial cancels a task).
10. **Replay and bench.** `EndpointReplay.swift` on `SpeechFrontEnd`, `fastStopMs`; `speech-bench --partials`.
    Test: run the bench on the same corpus, both settings.
11. **Docs.** `docs/configuration.md`, `docs/using-nohands.md`, `docs/cli.md`.
