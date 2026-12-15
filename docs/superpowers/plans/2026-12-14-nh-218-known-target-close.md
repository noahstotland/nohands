# NH-218 plan: known-target close, fast text deletions, short hold, left-open items

Spec: [2026-12-14-nh-218-known-target-close-design.md](../specs/2026-12-14-nh-218-known-target-close-design.md)

0. **Verify before and after.** `swift build --disable-keychain` clean; `scripts/test.sh` passes. Bench baseline:
   the `origin/main` CLI binary, saved before any change, on the corpus this branch generates.
1. **Core rule.** `Sources/NoHandsCore/KnownTargets.swift` (`KnownTargets`, `Names`, `key`, `named`, `closes`).
   Test: `Tests/NoHandsCoreTests/KnownTargetsTests.swift`, one table (family, set, name, closes).
2. **Policy.** `EndpointPolicy.wait(... known:)`, the known-target check, `isDestructive` without undoable deletions.
   Test: `EndpointPolicyTests` table rows for deletions and destructive commands; a known-targets table.
3. **Bench fields.** `SpeechPhrase.known`, `SpeechCorpusEntry.known`; `EndpointReplay.run(... known:)`;
   `SpeechBenchCommand` passes it; `scripts/speech-corpus.json` known targets and two must-wait phrases.
   Test: existing `SpeechBenchTests` keep passing (decode of a manifest without the field).
4. **Sources.** `Sources/NoHandsMac/KnownTargetSources.swift`; `ActionExecutor.onKeptRead` hook; wiring in
   `VoicePipeline.start` (running, installed, menus after a menu command). Test: `KnownTargetSourcesTests` (kept
   read fresh vs notified, app switched, too old; apps nil before the scan).
5. **Short hold.** `completeWindowMs: config.mergeWindowCompleteMs` in `VoicePipeline` and `EndpointReplay`.
   No unit test (a pass-through); covered by the docs and the bench header.
6. **Left-open items**, each with its test in `Tests/NoHandsMacTests`:
   - packs reach the runner (`VoicePipelineTests`);
   - near miss in the command log (`VoicePipelineTests`);
   - echoed stop partial ignored (`VoicePipelineTests`);
   - dropped closed utterance releases the merge (`VoicePipelineTests` or `MergeBufferTests` via the drop handler);
   - `abandoned` job after a queued partial clears the row (`ASRLoopTests`);
   - macro takeover row (`VoicePipelineTests`).
7. **Docs.** `docs/configuration.md`, `docs/using-nohands.md`, `docs/cli.md`.
8. **Bench.** Generate the corpus, run both builds, write the numbers into the PR.
