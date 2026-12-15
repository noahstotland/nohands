# NH-214: Match inflected verbs, split compounds and near-miss stop words; never match a hesitation sound

**Date:** 2026-12-14
**Status:** Shipped
**Ticket:** [NH-214](https://github.com/noahstotland/nohands/issues/214)
**Shipped:** in PR #216, with differences: [as-built](../as-built/2026-12-14-nh-214-matching-follow-up.md)

## Goal

After NH-191 the speech benchmark still sends about one command in six to the model, and some of those misses follow
patterns a text rule can handle without guessing more widely:

- the recognizer writes the first verb as a sentence would ("Dragged 5 to 12.", "Skipped ahead 30 seconds."), so
  nothing parses;
- a compound the grammar writes as one word arrives as two ("Clear scroll back." in Terminal), and only the fixed
  NH-191 list of compounds is undone;
- during a task a near miss of a stop word ("Aboard." for abort, "Hold." for halt) goes to the model, because near
  matching is refused for everything that interrupts;
- "Hmm." near-matches `home` and presses the Home key (a false accept NH-191 introduced);
- a leading h ("Select Hall.") or a lost final consonant counts as a full edit, the same as any other letter.

Every NH-191 safety rule stays: a near miss never reaches a refused phrase (destructive, asks first, mode, held
button), never presses Return or Space, and the words after `type`, `spell`, `search` and the other verbatim leads are
never rewritten. A wrong command is worse than a trip to the model, so no threshold is loosened to catch acoustic
errors ("Presents." for go back stays the model's).

## What gets built

### 1. Hesitations never match (`CommandCanonical.swift`, `CommandGrammar.swift`)

`CommandCanonical.isBackchannel(_ transcript: String) -> Bool`: true when every word (split on spaces and hyphens,
punctuation dropped) is a hesitation or backchannel sound: `uh`, `uhh`, `um`, `umm`, `uhm`, `er`, `erm`, `ah`, `ahh`,
`aah`, `oh`, `ohh`, `ooh`, `eh`, `huh`, or a word made only of `h` and `m` with at least one `m` (`hm`, `hmm`, `mm`,
`mhm`, `mmhmm`). So `uh huh`, `Uh-huh.`, `mm-hmm` and `Hmm.` are backchannels; `yeah`, `okay` and `home` are not.

`CommandGrammar.match` returns nil for a backchannel before any pass, so no exact, canonical, inflected or near match
can run. The words go on as they do today when the grammar has nothing (the mode machine decides).

### 2. Compounds from the phrase table, both ways (`CommandCanonical.swift`, `CommandGrammar.swift`)

`struct PhraseVocabulary: Sendable` (in `CommandCanonical.swift`): the set of words and the set of adjacent word pairs
("full screen", "lock screen") of a list of phrases. `CommandGrammar` builds one for the global set (every table key,
the fixed pattern phrases, the number heads, the click prefixes) once, one per built-in pack app once, and one per call
for an installed pack, the same way `CommandGrammar+Near.swift` builds its candidates.

`CommandCanonical.compounds(_ folded: String, vocabulary: PhraseVocabulary) -> String`, word level, on folded text:

- **join**: two neighbouring words whose concatenation is a word of the vocabulary become that word
  (`scroll back` to `scrollback` when Terminal is in front, `back space` to `backspace`, `un mute` to `unmute`,
  `skip a head` to `skip ahead`);
- **split**: a word that is not in the vocabulary and is two vocabulary words run together, where that pair of words is
  next to each other in some phrase, becomes the two words (`fullscreen`, `lockscreen`, `pagedown`, `doubleclick`);
- after a verbatim lead (`type`, `spell`, `select`, `go to`, …, the same lead `fold` keeps raw) only the lead is looked
  at, so payloads are never joined or split.

`match` tries it inside the canonical pass: `fold(tidy)` first, as today; if that does not parse, `compounds` of it,
also kind `.canonical`. Trying the plain fold first keeps `click screen shot` a name and only rewrites words that did
not parse. The NH-191 compound list in `fold` loses every entry the vocabulary now covers (`screen shot`, `back space`,
`spot light`, `un mute`, `un do`, `re do`, `fullscreen`, `pageup`, `pagedown`, `doubleclick`, `rightclick`,
`lockscreen`); it keeps `left click` to `click` and `nevermind` to `never mind`, which are not compounds of a phrase.

A compound is a spelling, not a guess: like `Back space.` in NH-191 it reaches the phrase whatever it does, so
`Clear scroll back.` in Terminal is `clear scrollback`.

### 3. The first verb in its base form (`CommandCanonical.swift`, `CommandGrammar.swift`, `CommandGrammar+Near.swift`)

`CommandCanonical.baseVerb(_ transcript: String, starts: Set<String>) -> String?`: the transcript with its first word
replaced by its base form, keeping every other word exactly as spoken, when:

- the first word (lowercased, punctuation dropped) is not itself in `starts`;
- one of its base forms is in `starts`, tried in this order: `-ied` to `-y` (`copied`), `-ed` dropped (`clicked`,
  `switched`, `scrolled`), `-d` dropped (`closed`, `paused`), `-ed` and a doubled consonant dropped (`dragged`,
  `skipped`), `-ies` to `-y`, `-es` dropped (`switches`, `presses`), `-s` dropped (`clicks`, `opens`);
- the base is not a stop word (`stop`, `cancel`, `halt`, `abort`): `stopped` stays a stop and nothing else.

Else nil. `starts` is the set of words that start a command: the first words of the global table keys, the fixed
pattern phrases and the number heads, the leads of the pattern rules (`press`, `move`, `scroll`, `find`, `drag`,
`zoom`, `open`, `go`, `search`, `spell`, `type`, `click`, `select`, `delete`, `replace`, `make`, `say`, `fix`,
`proofread`, `translate`, `rewrite`, `skip`, `volume`, `turn`, `set`, `switch`, `menu`, `tab`), and the first words of
the front app's pack phrases.

`match` runs it after the canonical pass and before the near pass: on `baseVerb(tidy)`, then its `fold`, then its
`compounds`. A hit is kept only when a near miss could reach it (`allowsNear` and not a refused action, as for a near
miss), with two more action kinds allowed because the rest of the words are exact: a numbered drag (`.drag`) and
opening a file (`.openFile`). Its kind is `.approximate(phrase:)` with the base-form words, so the destructive walk
and every caller treat it as a guess. So `Dragged 5 to 12.` drags, `Skipped ahead 30 seconds.` skips, `Clicked save`
clicks `save`, and `Closed tab.`, `Deleted word.`, `Stopped dictating.` and `Typed hello` do not run (hard word, mode
change, typed text).

### 4. Cheap edits for a weak leading h and a lost final stop (`PhoneticMatch.swift`)

`NearMatch.Phrase` keeps, next to its letters and sound key, which positions are weak:

- in the letters: an `h` that starts a word and is followed by a vowel, and a word's last letter when it is a stop
  (`p`, `b`, `t`, `d`, `k`, `g`, `c`);
- in the sound key: the leading-vowel marker `A` at the start of a word (it is what a dropped or added `h` changes:
  `hall` is `L`, `all` is `AL`), and a word's last code when it is a stop (`P`, `T`, `K`).

`EditDistance.weighted(_:_:_:_:)` counts in half edits: inserting or deleting a weak position costs 1, any other edit 2
(a swap of neighbours 2). `NearMatch.score` uses it for both the key distance `p` and the letter distance `e`, with every
NH-191 bound doubled (`p ≤ 2`, `e ≤ 2 × maxLetterEdits`, the homophone rule's `e ≤ 2 × ceil(0.3 × letters)`, score
`3p + e`, margin 4). An edit that is not weak costs what it did before, so every pair NH-191 found close is still
close with the same score doubled; two weak edits now cost what one plain edit did. The prefilters widen to match (key
lengths at most 2 apart, letter counts at most `2 × maxEdits` apart). `Hit.score` and `runnerUp` are in half edits.

The margin rule still decides: a cheap edit that brings a second phrase as close is a tie and nothing runs.

### 5. A near miss after a verbatim lead may reach a phrase with that lead (`CommandGrammar.swift`, `CommandGrammar+Near.swift`)

Today a transcript that starts with a verbatim lead (`select`, `delete`, `find`, …) and has more words never reaches the
near pass. Now it may, but only against candidates whose words start with the same lead words, as heard, and never
the number-slot pass. `select hall` with no text field focused (so `select <words>` did not parse) reaches
`select all`; the words after the lead are never rewritten into a payload, because only whole table phrases are
candidates. `spell`, `type`, `go before` and `go after` have no such phrases, so nothing changes for them; `search` does only in a pack (`search mail` in Mail), and those phrases open its search (a shortcut, never typed words).

### 6. Near-miss stop words while busy (`TaskGuards.swift` § `StopWords`, `AttentionGate.swift`, `SpeechBench.swift`)

`StopWords.isStop(_ transcript: String, busy: Bool = false)`. With `busy` false (the default, every call site today) it
is exactly today's rule. With `busy` true (a task runs or NoHands is speaking) it is also true when the whole
transcript sounds like one of the stop phrases (`stop`, `stop it`, `stop that`, `cancel`, `cancel that`, `never mind`,
`abort`, `halt`, `stop the task`, `no stop`) under a stricter rule than commands use
(`NearMatch.soundsLike(_:_:)`):

- the same sound key (no key edit at all, not even a weak one), the same number of words;
- both 4 letters or more, letter counts at most one apart, letters at most `ceil(0.3 × letters)` edits apart (in half
  edits, weak ones counting half);
- the transcript is not a phrase of the global command table.

So, while busy, `Aboard.` is abort and `Hold.` is halt; `stop the music`, `stop dictating`, `it stopped working`,
`hold click` and `lot` (3 letters) are not stops. With nothing running nothing changes: `Aboard.` goes where it goes
today.

`AttentionGate.isStop(_:busy:)` passes `busy` through (default false). `SpeechBench.outcomes` already scores a stop "as
it is heard while a task runs", so it passes `busy: true` in its two stop checks. The pipeline call sites in
`NoHandsMac` are not changed here (another ticket owns `VoicePipeline.swift` and `MergeBuffer`); the ones that should
pass `busy: true` are `VoicePipeline.busy(_:)` (a task runs), `VoicePipeline.ownVoiceHeard(_:trace:)` (NoHands is
speaking), and `MergeBuffer.transcript` and `earlyTranscript` while either is true, so a near-miss stop is not merged.

### 7. Docs (`docs/voice-commands.md`)

The near-miss paragraph says what is new: the first verb's base form, compounds both ways, the cheap h and final
stop, a phrase with a verbatim lead, and that a hesitation alone never runs anything. The `stop` row says that during a
task or speech a word that sounds like a stop phrase stops too.

## Calls I made

- **An inflected verb is treated as a guess, not a spelling.** It runs only what a near miss may run (plus a numbered
  drag and opening a file), and is reported as `.approximate`. `Closed tab.` closing a tab would be a wrong command
  when the speaker said something else; it goes to the model, as it does today.
- **A compound is treated as a spelling.** `Clear scroll back.` clears Terminal's scrollback, as `Back space.` presses
  Delete since NH-191. The words are the phrase's own words; only the space differs.
- **Inflection uses the brief's rule (the base starts a command), not a verb list.** A plural noun at the start can be
  de-inflected too (`tabs 3` is `tab 3`), but only into what a near miss may run.
- **No irregular past tenses** (`went to`, `took a screenshot`): none showed up in the benchmark misses.
- **The vowel-onset marker is cheap in the key, not only after an h.** The key drops `h`, so a dropped or added `h`
  only shows as that marker; a cheap marker also makes `pen`/`open` a half edit in the key, while the letters still
  count the vowel in full.
- **The stop near miss compares only the stop phrases, with an identical sound key.** `Nostar.` (no stop) and
  `A bought.` (abort) differ in the key and stay the model's: catching them needs looser key rules that would also
  stop tasks on ordinary words.
- **`SpeechBench.swift` and `AttentionGate.swift` get a one-line, additive change each** (outside this ticket's files),
  because the benchmark models a running task and the ticket asks for stop numbers. Both default to today's behaviour.
- **The pipeline is not wired here.** The brief keeps `VoicePipeline.swift` and `MergeBuffer` with NH-205; until it
  passes `busy: true`, the app behaves as today and only the benchmark and tests see near-miss stops.
- **`Hit.score` changes unit to half edits.** Nothing outside `PhoneticMatch.swift` reads it.

## Testing

Table-driven, one test per rule (Swift Testing, `Tests/NoHandsCoreTests/CommandMatchingTests.swift` and
`TaskGuardsTests.swift`), must-not-match rows in the same table:

- Hesitations: `Hmm.`, `mm`, `Uh-huh.`, `mhm`, `huh`, `oh`, `er` match nothing (with Finder in front too); `home`,
  `right` still match.
- Compounds: `Clear scroll back.` in Terminal, `press back space`, `skip a head`, `lockscreen`, `Fullscreen.` reach the
  phrase; `click screen shot` keeps its name; `type back space` types its words.
- Inflected verbs: `Dragged 5 to 12.`, `Skipped ahead 30 seconds.`, `Clicked save`, `Scrolled down`, `Switches to tab 3`,
  `Presses command s`; refused: `Closed tab.`, `Deleted word.`, `Stopped dictating.`, `Typed hello`, `Pressed enter`.
- Cheap edits: `Select Hall.` reaches `select all`; a weak edit that ties two phrases still refuses; `NearMatch`
  winner table gains a row where one weak edit wins and one where it does not beat the margin.
- The NH-191 destructive one-edit walk runs unchanged and passes.
- Stops: one table with `busy`: `Aboard.`, `Hold.` stop while busy; `stop the music`, `stop dictating`, `hold click`,
  `lot`, `it stopped working` never; and every busy row is not a stop when not busy.

Benchmark: `scripts/make-speech-corpus.sh`, then `nohands-cli speech-bench .build/speech-corpus`, on `origin/main` and on
this branch, same corpus; both overall lines and the by-expectation tables go in the PR.

Manual (not run here: needs the microphone and a running task): say `dragged 5 to 12` with labels showing, and
`aboard` during a task once the pipeline passes `busy`.
