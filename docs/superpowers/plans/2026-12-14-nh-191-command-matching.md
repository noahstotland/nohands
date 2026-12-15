# NH-191: Command matching despite recognition errors: Plan

Spec: `docs/superpowers/specs/2026-12-14-nh-191-command-matching-design.md`

1. **Phonetic key and near match.** New `Sources/NoHandsCore/PhoneticMatch.swift` (`PhoneticKey`, `NearMatch`, edit distance). Test (in `CommandMatchingTests`): a table of pairs that share a key and pairs that must not; `NearMatch` accepts a unique close candidate and refuses ties and short phrases.
2. **Canonical form.** New `Sources/NoHandsCore/CommandCanonical.swift` (`tidy`, `fold`, compound table). Tested through the grammar in step 3.
3. **Grammar passes and rule fixes.** `CommandGrammar.match` runs tidy, then fold, then near; `GrammarMatch.kind`; `parseClick` (`on`, `the`, `number`), `parsePress` (`plus`), bare chords. `NumberWords` homophones. Tests (in `CommandMatchingTests`): canonical table, click table, approximate table (by error class, with refusals), and the destructive one-edit walk; `NumberWordsTests` homophone rows.
4. **Names.** `LabelAssigner.match(named:in:)` and `find(named:in:)` on top of it; `TargetResolver.element` uses it. Tests: `LabelAssignerTests` ranking table; `TargetResolverTests` ambiguous near row.
5. **Stops.** `StopWords.isStop` widened. Test: `TaskGuardsTests` stop table.
6. **Hold.** `UtteranceMerger` command words and `completeWindowMs`; `AppConfig.mergeWindowCompleteMs`. Tests: `UtteranceMergerTests` hold table (rewritten rule), `AppConfigTests` default, decode, clamp.
7. **Docs.** `docs/voice-commands.md` (new phrases, near matching, stops), `docs/configuration.md` (new key).
8. **Verify.** `swift build --disable-keychain`, `scripts/test.sh`.
