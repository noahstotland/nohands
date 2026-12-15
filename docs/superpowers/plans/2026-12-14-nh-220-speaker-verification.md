# NH-220 plan: speaker verification

Spec: [2026-12-14-nh-220-speaker-verification-design.md](../specs/2026-12-14-nh-220-speaker-verification-design.md)

Task 0 (verification, run before the PR): `swift build --disable-keychain` clean, `scripts/test.sh` passes, the
speaker bench on a generated corpus prints its tables.

1. **Core voice print** — `Sources/NoHandsCore/VoicePrint.swift` (`VoicePrint`, `SpeechSpan`).
   Test: `Tests/NoHandsCoreTests/VoicePrintTests.swift`, one decode table plus mean and score.
2. **Core accept rule** — `Sources/NoHandsCore/SpeakerRule.swift` (`SpeakerVerdict`, `SpeakerCommandClass`,
   `SpeakerThresholds`, `SpeakerRule.verdict`, `isSpeaking`, `commandClass`).
   Test: `Tests/NoHandsCoreTests/SpeakerRuleTests.swift`, a table each for verdict, class and speaking window.
3. **Config keys** — `AppConfig.speakerThreshold`, `speakerShortThreshold`, `speakerConfidentThreshold`, and
   `speakerThresholds`. Test: one table in `AppConfigTests.swift`.
4. **Embedder and store** — `Sources/NoHandsMac/SpeakerEmbedder.swift`, `VoicePrintStore.swift`,
   `VoiceEnrollment.swift`. Test: `Tests/NoHandsMacTests/VoicePrintStoreTests.swift` (round trip, modes, delete).
5. **Gate and tap** — `Sources/NoHandsMac/VoiceGate.swift` (`SpeakerTap`, `VoiceGate`).
   Test: `Tests/NoHandsMacTests/SpeakerTapTests.swift` (take table).
6. **Own voice sample** — `FeedbackSpeaker.swift`: `voiceSample()` on the protocol (default nil) and the synthesized
   sentence in `FeedbackSpeaker`. No unit test (needs the speech synthesizer); covered by the bench's self set.
7. **Pipeline wiring** — `VoicePipeline.swift`: `setVoicePrint`, the tap line in `start()`, `voiceGateDrops` in
   `handle`, the cut moved after the gate. Test: `VoicePipelineTests` cases with a fake embedder (other voice dropped
   and logged without words; stop from any voice; no print, no change).
8. **CLI** — `Sources/nohands-cli/EnrollCommand.swift`, `main.swift` registration and usage; `SpeechBenchCommand.swift`
   `--enroll`/`--system-voice` and the speaker tables; `"self": true` marks in `scripts/speech-corpus.json`.
   No unit test (CLI glue); checked by running the bench.
9. **Menu** — `AppDelegate.swift`: Enroll My Voice…, Delete Voice Print, load at launch. Manual check only.
10. **Calibrate** — generate the corpus, run the speaker bench, set the threshold defaults, update the spec numbers.
11. **Docs** — `docs/privacy.md`, `docs/configuration.md`, `docs/using-nohands.md`, `docs/cli.md`.
