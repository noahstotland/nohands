# NH-228 plan: pack commands, optional continuations, known sites, end-of-utterance model, cut-offs

Spec: [2026-12-14-nh-228-close-sooner-design.md](../specs/2026-12-14-nh-228-close-sooner-design.md)

0. **Verify before and after.** `swift build --disable-keychain` clean; `scripts/test.sh` passes. Bench baseline:
   the `origin/main` CLI binary, saved before any change, on one corpus from `scripts/make-speech-corpus.sh`.
1. **Policy: pack classes and destructive by guard tables.** `EndpointPolicy.isDestructive(_:frontmost:)`, pack
   menu steps not spoken text. Test: `EndpointPolicyTests`, a pack table (front app, phrase, wait, held).
2. **Policy: optional continuations and known sites.** `EndpointPolicy.takesOptionalContinuation`,
   `KnownTargets.closesSite`. Test: `EndpointPolicyTests` rows (phrase, wait, optional); `KnownTargetsTests` site rows.
3. **Policy: end-of-turn rule.** `EndpointPolicy.closesOnEndOfTurn`. Test: one table (phrase, mode, attention,
   closes).
4. **Merge buffer.** `optional` and `endOfTurn` closures, `endOfTurn:` on the pause and early calls, the hold for
   optional continuations, `partial` marks speech active. Test: `MergeBufferTests` table (early "volume up" with and
   without a continuation emits once; end-of-turn early pass releases a task request, never a destructive one).
5. **Config.** `AppConfig.endOfTurnModel`. Test: `AppConfigTests` row for default and parsing.
6. **Model wrapper and feed.** `Sources/NoHandsMac/EndOfTurnModel.swift` (`EndOfTurnModel`, `EndOfTurnFeed`);
   `ASRJob.endOfTurn`; `runASR` passes it; `VoicePipeline.start` loads the model in the background. Test: a fake
   detector drives `EndOfTurnFeed` (fed once per sample, reset on close, tags only pause and early jobs).
7. **Bench.** `EndpointReplay.run(frontmost:endOfTurn:)`, `Report.cutOff`; `SpeechResult.cutOff`, `endOfTurnMs`;
   `SpeechTally.cutOffs`, `slowCommands`; `SpeechBench.endOfTurnRows`; `speech-bench --end-of-turn`, the app per
   clip, the new lines. Test: `SpeechBenchTests` rows for the counts and the end-of-turn rows.
8. **Measure.** Bench on `origin/main` and this branch (end of turn off and on), same corpus. Set the
   `endOfTurnModel` default from the result.
9. **Docs.** `docs/configuration.md`, `docs/using-nohands.md`, `docs/cli.md`.
