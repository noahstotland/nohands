# NH-214: Matching follow-up: Plan

Spec: `docs/superpowers/specs/2026-12-14-nh-214-matching-follow-up-design.md`

0. **Baseline.** `scripts/make-speech-corpus.sh`, then `nohands-cli speech-bench .build/speech-corpus` from a copy of the `origin/main` binary. Kept in the scratchpad for the PR.
1. **Hesitations.** `CommandCanonical.isBackchannel`; `CommandGrammar.match` returns nil for one. Test: `CommandMatchingTests` hesitation table (with `home`, `right` as must-still-match rows).
2. **Weighted distance.** `PhoneticMatch.swift`: weak positions on `NearMatch.Phrase`, `EditDistance.weighted`, `score` in half edits, `soundsLike` for stops. Tests: `nearMissesReachTheOneCloseCommand` gains the cheap-edit rows; `nearMatchNeedsOneClearWinner` gains a weak-edit winner row and a tie row; the destructive walk unchanged.
3. **Compounds.** `PhraseVocabulary`, `CommandCanonical.compounds`; trimmed `fold` table; vocabularies in `CommandGrammar+Near.swift`; second try in the canonical pass. Test: `CommandMatchingTests` compound table; NH-191 canonical table unchanged.
4. **Verbatim lead near miss.** `approximate(_:frontmost:textFocused:lead:)` limits candidates to the lead. Test: rows in the near table (`Select Hall.`) and refusals (`type`, `spell`).
5. **Inflected verbs.** `CommandCanonical.baseVerb`, start words, `allowsNear(..., inflected:)`, the pass in `match`. Test: `CommandMatchingTests` inflection table with refused rows.
6. **Stops.** `StopWords.isStop(_:busy:)`, `AttentionGate.isStop(_:busy:)`, `SpeechBench.outcomes` passes `busy: true`. Test: `TaskGuardsTests` busy table (each row also not a stop when not busy).
7. **Docs.** `docs/voice-commands.md` near-miss paragraph and `stop` row.
8. **Verify.** `swift build --disable-keychain`, `scripts/test.sh`, then the benchmark on this branch with the same corpus.
