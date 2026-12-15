# Plan: NH-192 speech benchmark

**Spec:** [2026-12-14-nh-192-speech-bench-design.md](../specs/2026-12-14-nh-192-speech-bench-design.md)
**Ticket:** [NH-192](https://github.com/noahstotland/nohands/issues/192)

## Task 0: verify

`swift build --disable-keychain` clean; `scripts/test.sh` passes.

## Tasks

1. **Scoring core.** `Sources/NoHandsCore/SpeechBench.swift`: manifest types, `SpeechScore.wordErrors`,
   `SpeechBench.outcomes` and `verdict`, `SpeechTally` and the report shape.
   Test: `Tests/NoHandsCoreTests/SpeechBenchTests.swift` tables for word errors, outcomes, verdicts, tallies.
2. **Corpus core.** In the same file: `SpeechCorpusPlan`, `NoiseMixer`, `WAVFile`.
   Test: tables for the plan, the mixer's ratio and determinism, the WAV round trip.
3. **Replay options.** `Sources/NoHandsMac/EndpointReplay.swift`: `mode`, `realTime`, `trueEnd`; report `holdMs`,
   `asrTotalMs`, `audioSeconds`. Defaults keep `bench` and `endpoint-test` unchanged.
   Test: none (needs the speech models); `bench` output unchanged is a manual check.
4. **Phrase list.** `scripts/speech-corpus.json`, about 175 phrases. Check: `make-speech-corpus` prints no
   mismatch warnings on this branch.
5. **Generator.** `Sources/nohands-cli/SpeechCorpus.swift` (`make-speech-corpus`), `scripts/make-speech-corpus.sh`,
   `.gitignore`. Check: generates at least 300 files and a manifest.
6. **Bench.** `Sources/nohands-cli/SpeechBench.swift` (`speech-bench`), registered in `main.swift` (usage and
   switch). Check: runs on the generated corpus, prints the tables and writes the JSON.
7. **Recorder.** `record-corpus` in `Sources/nohands-cli/SpeechCorpus.swift`. Check: builds; not run (microphone).
8. **Docs.** `docs/cli.md`, `Tests/Fixtures/audio/README.md`.
9. **Baseline.** Run the bench, put the numbers and the exact command in the PR Proof and the as-built note.
