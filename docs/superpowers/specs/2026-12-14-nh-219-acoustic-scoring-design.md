# NH-219: Use the audio to choose between commands and on-screen names

**Date:** 2026-12-14
**Status:** Shipped
**Shipped:** in PR #226, with differences: [as-built](../as-built/2026-12-14-nh-219-acoustic-scoring.md)
**Ticket:** [NH-219](https://github.com/noahstotland/nohands/issues/219)

## Goal

Recognition picks the words W that maximize P(audio | W) x P(W). Parakeet's P(W) is general English, so a clipped,
noisy "tab" loses to "time" and "go back" to "presents". In command mode the user is almost always saying one of a few
hundred known phrases or a name on the screen. We cannot change the recognizer's prior, but we can score a closed set
of candidate phrases against the same audio with a second acoustic model and act on a candidate when the audio supports
it about as well as the free transcript. Ordinary speech must not be bent into commands, and NH-191's refused classes
(close, quit, delete, send, lock, Return, Space, a held state, asks first) still need the exact words.

## What gets built

### The scoring model: FluidAudio's Parakeet CTC 110M (pinned 0.18.2, no package change)

FluidAudio ships `CtcModels` (the Parakeet CTC 110M encoder, ~100 MB in its model cache, downloaded on first use) and
`CtcKeywordSpotter`, whose public `spotKeywordsWithLogProbs` returns the per-frame token log-probabilities (80 ms frames;
the audio is padded to the model's 15 s window, so encoding costs the same for any short clip). Its
`VocabularyRescorer`/`VocabularyBoostingSession` replace words inside a transcript using token timings, which
`ParakeetTranscriber` does not keep and which do not fit whole-phrase command choice; they are not used. The scorer is
our own:

- **`Sources/NoHandsMac/AcousticScorer.swift`** (new, actor): loads the models, `frames(_ samples:)` (encode once),
  `scores(_ phrases:frames:) -> [AcousticScore]` (cached tokenization), and `alignment(tokens:frames:blank:)`: the
  Viterbi log-likelihood of the phrase's best CTC alignment over every frame (blank-expanded sequence, a blank needed
  between repeated tokens). Every phrase is scored over the same frames, so scores compare directly.
- **`Sources/NoHandsMac/CasedTokenizer.swift`** (new): SentencePiece BPE over the model's own `tokenizer.json`, keeping
  case. FluidAudio's tokenizer lowercases first, but this head writes cased text ("▁L" for a sentence-initial "Left"), and
  a short command is mostly its first word. Both the transcript and the candidates are scored in one written form
  (`AcousticCandidates.written`: letters, digits and apostrophes, first letter capitalized), so neither gains by
  punctuation or case.

### Core: `Sources/NoHandsCore/AcousticCandidates.swift` (new)

- `AcousticSource` (`command`, `name`, `stop`), `AcousticCandidate { text, source, outcome, refused }` (`outcome` is
  the described actions, so synonyms are not each other's runner-up; `refused` is `CommandGrammar.allowsNear` false: the
  same rule NH-191's near-miss pass uses) and `AcousticContext { mode, frontmost, screenNames, appNames, vocabulary,
  taskRunning }`.
- `shouldScore(_:seconds:context:grammar:macros:)`: command mode, at most 3 s of audio and 5 words, not a stop phrase,
  not a macro, and not a grammar command as heard (the tidy or canonical pass hit). A near miss (the approximate pass) is
  scored. A name-taking command as heard ("click for the two") is scored when its name is not one of the known names and
  some are known. Exact commands skip scoring, so the common path costs nothing.
- `build(for:context:grammar:cap:)`, ranked then capped (1500): the stop phrases while a task runs; then, when the
  transcript starts with a name-taking lead (`click`, `double click`, `right click`, `triple click`, `middle click`,
  `open`), that lead with each known name (screen names for clicks, app names for `open`, then the user's `vocabulary`
  `say` words; at most 150 per source, 1-4 words, 40 characters, with a letter, each once); then the front app's pack
  phrases; then the global table and fixed pattern phrases (`CommandGrammar.globalNearCandidates`) and the numbered
  commands in digits (`click 1-99`, `double click`, `right click`, `move to`, `zoom 1-80`, `tab 1-9`, `switch to tab
  1-9`, `volume up/down 1-10`). Refused phrases stay in the set so a refused best candidate keeps the transcript instead
  of passing to the next one. The global part is worked out once.

### Core: `Sources/NoHandsCore/AcousticChoice.swift` (new): the accept rule

`AcousticChoice.decide(transcript:candidates:frames:margins:taskRunning:) -> AcousticVerdict` with
`AcousticReason` `accepted`, `noCandidate`, `refused`, `noTask`, `belowTranscript`, `runnerUpClose`. Scores are
length-normalized: `(raw + tokenBonus x tokens) / frames`. The bonus per token is needed because the CTC head is sure of
blank on most frames, so a phrase with fewer tokens loses little for the speech it leaves out (measured: "click train"
outscored "click clack goes the train" on that very audio). The best candidate replaces the transcript only when it is
not refused, is not a stop with no task running, scores at least the transcript plus `acousticMargin`, and beats the
best candidate with a different outcome by `acousticRunnerUpMargin`. An unalignable transcript keeps itself.

### Mac: `Sources/NoHandsMac/AcousticRescorer.swift` (new, actor)

`load()` loads the scorer in the background (download on first use). Until it has loaded, or when it fails, every
transcript passes through as today, and the failure is logged and shown once (`onNotice`). `rescore(_:audio:)` runs the
cheap checks first (words, seconds, stop), then asks for the context, then `shouldScore`, builds candidates, scores
and decides, logs `[acoustic] <reason> transcript=… best=… runnerUp=… candidates=… frames=… <ms>` with the words in
the private part, and returns the words to act on plus an `AcousticRecord` (heard, verdict, scores, time).

### Wiring (kept narrow)

- `VoicePipeline.runASR` gains `rescore: (@Sendable (String, [Float]) async -> String)?`; the full pass runs it on the
  corrected transcript. Early, pause and partial passes are untouched (they only close on complete commands).
- `VoicePipeline`: an `acoustic` rescorer made in `init` when `acousticScoring` is on, loaded at `start`, and
  `acousticContext()` (mode, front app, `executor.keptNames()`, `AppNames.current()`, vocabulary, `isTaskActive`).
- `ActionExecutor+KeptRead.swift`: the kept-read check moves into `servableKeptRead()`, used by `lookupElements` and a
  new `keptNames()`: names come only from a read NH-204's rules say may still serve; no screen walk is started for this.
- `Sources/NoHandsMac/AppNames.swift` (new): running apps, then `.app` names in the usual folders (listed once, off the
  audio path).
- `EndpointReplay.run` passes `rescore` through (additive) so the benchmark runs the same path.

### Config (`AppConfig`)

`acousticScoring` (Bool), `acousticMargin` (per frame, clamped -2...2), `acousticRunnerUpMargin` (per frame, 0...2);
lenient parsing. Defaults are set from the benchmark calibration; the feature ships off unless the benchmark shows a
gain with no rise in false accepts.

### Benchmark (`nohands-cli speech-bench`, `scripts/speech-corpus.json`)

- `--scoring on|off|shadow` (shadow scores every eligible file but never replaces), `--margins <t>,<r>`, `--scores
  <file>` (each scored file's best candidates with the verdict each would get, JSON lines, for calibration).
- Each file is scored with its manifest `screenNames` (new optional field on `SpeechPhrase`/`SpeechCorpusEntry`) as
  the screen and app names, and with a task running, so stop phrases compete on every file (the worst case for false
  stops). `SpeechResult` gains `acoustic` (the reason) and `acousticMs`; the summary prints how many files were scored
  and replaced, the reasons, and the time per scored file.
- 20 new phrases in a `screen names` family: 16 commands naming on-screen items or apps ("click pricing", "double click
  budget", "open figma") and 4 distractors that mention those names, each with its names supplied.

### Docs

`docs/configuration.md` (the three keys, the model download, the calibration result), `docs/privacy.md` (screen names
and app names are used on the Mac only for this and sent nowhere; the model is downloaded once), `docs/cli.md` (the new
flags).

## Calls I made

- **Scorer.** The 110M CTC model, scored with our own whole-utterance Viterbi alignment and our own cased tokenizer,
  instead of FluidAudio's `VocabularyRescorer` (span replacement inside a sentence, needs token timings, tuned for
  distinctive names) or its lowercase tokenizer (measured: lowercase "tab" scored worse than "time" on a clean "tab").
  The 0.6B CTC variant was tried once: a 2.2 GB download, and on a short "left" clip it still preferred "right"; not
  used. No FluidAudio upgrade: 0.18.3-0.18.7 change the rescorer, not the encoder.
- **Dictation is not rescored at all.** The ticket allows only the user's vocabulary entries there; doing that well needs
  word timings and span replacement inside long sentences, which this whole-phrase scorer does not do. `Vocabulary`'s
  text rewrite keeps handling known mishearings in dictation.
- **Names only follow a heard lead.** Name candidates are added only when the transcript starts with a name-taking lead,
  so "Blakers Medial" for "click first video" is not recovered; adding every lead with every name multiplies the set
  and the chances to bend ordinary speech. `switch to <app>` is not a grammar command, so it is not a lead.
- **Stop phrases** are candidates only while a task runs; a stop accepted on score halts the task like a heard stop
  (the merge buffer releases it at once). The benchmark scores every file as if a task ran.
- **Length normalization** is a fixed bonus per token, then per frame. The bonus is a calibrated constant, not a config
  key; the two margins are config keys as the ticket asks.
- **Short means** at most 3 s of audio given to the recognizer (it includes the trailing silence) and at most 5 words.
- **The benchmark's screen names double as app names** so `open <app>` clips need no machine's app list.
- **Off by default** unless the calibration shows more handled correctly with false accepts not rising.

## Testing

- `Tests/NoHandsCoreTests/AcousticScoringTests.swift`: one table each for when to score (mode, length, words, stop,
  macro, exact command, name known or not), building and ranking the set (stop first while a task runs, names in the
  heard lead and from the right source, pack before global, digits, cap), the refused classes (close, quit, delete,
  lock, Return, Space, hold click, a mode change, asks first, send), the accept rule (every reason, synonyms as
  runner-up, the token bonus, an unalignable transcript), and the config keys (defaults, values, clamps, wrong types).
- `Tests/NoHandsMacTests/AcousticScorerTests.swift`: a table for the CTC alignment (best path, held token, missing
  token, repeats need a blank, too many tokens, no tokens).
- Benchmark on this Mac, scoring off and on, same corpus (510 files): handled correctly, commands to model, false
  accepts, stop phrases, time added per utterance; the screen-names family with its names supplied; the margin
  trade-off.
- Not run (no microphone, no live app): the live pipeline with scoring on, the once-only notice when the model cannot
  load, kept-read names from a real screen.
