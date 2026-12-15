# NH-219: Use the audio to choose between commands and on-screen names: Plan

Spec: [2026-12-14-nh-219-acoustic-scoring-design.md](../specs/2026-12-14-nh-219-acoustic-scoring-design.md). Branch
`feat/nh-219-acoustic-scoring`. Verification after every task: `swift build --disable-keychain` clean; after tasks 1, 2
and 4 also `scripts/test.sh`. Tests follow `AGENTS.md` § Testing: one table per rule, test lines not above feature lines.

## Task 1: candidate set and accept rule (NoHandsCore)

- `Sources/NoHandsCore/AcousticCandidates.swift` (new): `AcousticSource`, `AcousticCandidate`, `AcousticContext`,
  `shouldScore`, `build`, `written`.
- `Sources/NoHandsCore/AcousticChoice.swift` (new): `AcousticScore`, `AcousticMargins`, `AcousticReason`,
  `AcousticVerdict`, `AcousticChoice.decide`.
- `Sources/NoHandsCore/AppConfig.swift`: `acousticScoring`, `acousticMargin`, `acousticRunnerUpMargin`, `acousticMargins`.
- Test: `Tests/NoHandsCoreTests/AcousticScoringTests.swift`: tables for when to score, the set, the refused classes, the
  accept rule, the config keys.

## Task 2: scorer and rescorer (NoHandsMac)

- `Sources/NoHandsMac/CasedTokenizer.swift` (new), `Sources/NoHandsMac/AcousticScorer.swift` (new),
  `Sources/NoHandsMac/AcousticRescorer.swift` (new, with `AcousticRecord`).
- Test: `Tests/NoHandsMacTests/AcousticScorerTests.swift`: a table for the CTC alignment.

## Task 3: wiring

- `Sources/NoHandsMac/VoicePipeline.swift`: `runASR(rescore:)` at the full pass; the rescorer made in `init`, loaded in
  `start`; `acousticContext()`.
- `Sources/NoHandsMac/ActionExecutor+KeptRead.swift`: `servableKeptRead()`, `keptNames()`.
- `Sources/NoHandsMac/AppNames.swift` (new). `Sources/NoHandsMac/EndpointReplay.swift`: pass `rescore` through.
- Test: none new (needs a microphone and a live screen; listed as manual checks).

## Task 4: benchmark, calibration, docs

- `Sources/NoHandsCore/SpeechBench.swift`: `screenNames` on phrases and entries; `acoustic`, `acousticMs` on results.
- `Sources/nohands-cli/SpeechBenchCommand.swift`: `--scoring`, `--margins`, `--scores`, the summary lines.
- `scripts/speech-corpus.json`: the `screen names` family.
- Calibrate on this Mac: `--scoring shadow --scores` once, sweep the token bonus and margins offline, then `--scoring
  off` and `--scoring on` on the same corpus; set the defaults (off unless the gain holds with no rise in false accepts).
- `docs/configuration.md`, `docs/privacy.md`, `docs/cli.md`.
- Full `scripts/test.sh`; merge `origin/main`; PR with the live checks listed as not run.
