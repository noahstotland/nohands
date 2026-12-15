# As-built: Match inflected verbs, split compounds and near-miss stop words; never match a hesitation sound

**Shipped:** in PR #216
**Ticket:** NH-214
**Spec:** [2026-12-14-nh-214-matching-follow-up-design.md](../specs/2026-12-14-nh-214-matching-follow-up-design.md)

## Differs from the spec

- The spec's weak edits (a leading h, a closing stop at half cost) apply to command near misses only. On-screen names (`LabelAssigner`, strictness `.name`) count every edit in full, as in NH-191; their scores only double to half edits.
- `StopWords.isStop` and `AttentionGate.isStop` keep their one-argument forms and gain a two-argument `isStop(_:busy:)`, not a defaulted parameter: existing callers pass them as function values (`tokens.contains(where: StopWords.isStop)`).
- `show desk top` now reaches `show desktop` as a compound (kind `.canonical`), not as a near miss; its NH-191 test row moved to the compound table.
- The `stop` row in `docs/voice-commands.md` says the near-miss stop is not in the app yet, because the pipeline does not pass `busy` until another ticket wires it.
- The inflected pass refuses more than `allowsNear`: a `press` chord without Command that is no table or pack phrase's chord (`Pressed control d` in Terminal), and a click by name on a button that is hard to take back (`LabelAssigner.nearRefused`: `Clicked Don't Save.`, `Clicked restart`). `LabelAssigner.nearRefused` is internal instead of private for this.
- The inflected pass refuses words left hanging on a function word (`Clicked to`, `Opened the`, `Zooms in`), as the near pass does.
- The inflected pass puts the first verb in its base form before `tidy`, not after (spec: `baseVerb(tidy)`), so the base verb's rules for closing words apply: `Clicked no thanks.` clicks No Thanks.
