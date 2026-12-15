# NH-191: Match spoken commands despite recognition errors: Design

**Date:** 2026-12-14  **Ticket:** [NH-191](https://github.com/noahstotland/nohands/issues/191)
**Status:** Shipped
**Shipped:** in PR #202, as specified

## Goal

The recognizer gives one string with no confidence and no alternatives. Today that string has to equal a grammar phrase, or the utterance goes to the model: slow, sometimes wrong, and impossible with the model off. Recognizer spellings ("Right-click.", "Screen shot.", "Command-S"), fillers ("um, click save"), the extra words people say ("click on save", "click number five"), number homophones ("click won") and one-letter slips ("scrolled own", "next tap") all fall through, or worse, act on the wrong thing ("click on save" looks for an element named "on save").

This change fixes that at the text level, in pure Core code with table tests:

1. a canonical form before the grammar,
2. approximate matching against the closed command set when the exact parse fails, never for a destructive command,
3. the same near-miss matching for on-screen names, with ambiguity reported,
4. wider stop phrases,
5. a short hold for a complete command that ends on a command word.

## What gets built

### 1. Canonical form (`Sources/NoHandsCore/CommandCanonical.swift`, new)

`enum CommandCanonical` with two functions, both pure and word-level:

- `tidy(_ transcript: String) -> String`: drops what is never part of a command and keeps the speaker's other words exactly as spoken (casing, punctuation), so payloads (`type`, `go to`, `search for`) are not changed:
  - hesitations anywhere: `uh`, `um`, `umm`, `uhm`, `er`, `erm`, `ah`, `hmm`, `mm`;
  - a leading run of `okay`, `ok`, `please`, `so`, `now`, `just`, `alright`;
  - a trailing `please`, `thanks`, `thank you`.
  After `click`, `scroll`, `go to` and the front app's typing leads (`jump to` in Slack) only a closing `please` is dropped (`click no thanks`, `jump to thanks`). After a lead that takes the user's own words (`type`, `spell`, `select`, `delete`, `replace`, `go before`, `go after`, `find`, `search`, `menu`, `translate`, `rewrite`, `say`) only the leading run is dropped, and the approximate pass never runs: typed words are the user's, `spell` must fail whole on a bad token, and `go after thanks` looks for "thanks". If tidying would leave nothing, the transcript is kept.
- `fold(_ transcript: String) -> String`: the matching form of a tidy transcript (after a lead that takes the user's words, `type`, `spell`, `go to`, `go before`, `go after`, `search` and the like, only the lead is folded, while any other `go …` such as `Go full-screen` is folded whole; so `Type: café` types `café` and `spell kilo é` still fails): lowercased; diacritics folded (`é` to `e`); ASR punctuation (`.,!?;"`) dropped; a hyphen, en or em dash, or colon between two word characters becomes a space (`Right-click`, `page-down`, `Command-S`, `wi-fi`); then the compound table rewrites whole-word runs to the grammar's spelling: `fullscreen` to `full screen`, `screen shot` to `screenshot`, `back space` to `backspace`, `pageup`/`pagedown` to `page up`/`page down`, `doubleclick`/`rightclick` to `double click`/`right click`, `left click` to `click`, `un mute`/`un do`/`re do` to `unmute`/`undo`/`redo`, `spot light` to `spotlight`, `lockscreen` to `lock screen`, `nevermind` to `never mind`.

### 2. The grammar uses it (`CommandGrammar.swift`)

`match(_:frontmost:textFocused:)` becomes three passes over the same rule chain (today's body becomes `matchRules(_:...)`, unchanged):

1. `matchRules(tidy(transcript))`: kind `.exact`.
2. If that fails and `fold` changes the text: `matchRules(fold(tidy(transcript)))`: kind `.canonical`.
3. If that fails: the approximate matcher (§ 3): kind `.approximate(phrase:)`.

`GrammarMatch` gains `public var kind: MatchKind` (`.exact`, `.canonical`, `.approximate(phrase: String)`), default `.exact`, so the CLI, the benchmark and a later ticket can tell how a phrase matched. `parse` keeps its signature and returns `match(...)?.actions`. The stop check that keeps a stop phrase away from packs still reads the raw transcript.

Rule changes inside the chain:

- `parseClick`: before a number or name, drops one leading `on`, then one leading `the`, then `number` when a number follows (`click on save`, `click on the save button`, `click number five`, `click on 5`, `double click on twelve`). A rest that is empty after that (`click on`) is no command (nil), so a pause after it is still merged (`click the` stays the filler-table `click`, as today). A name drops every leading `the` (`click the uh the send button`); `click the save` and `click the save button` keep their names as today.
- `parsePress`: drops `plus` between parts (`press command plus s`).
- A bare chord: two or more tokens, all modifiers (or `cmd`, `alt`, `ctrl`) and a final key, is `press` (`command s`, `command plus s`, `Command-S` after `fold`, `control shift tab`). Checked after the exact table and every pattern, before the click rules, so `command mode` stays a mode change.

`NumberWords` gains homophones that are only ever read where a number is expected: `won` (1), `tu` (2), `fore` (4), `ate` (8), next to today's `to`, `too`, `for`. Not `free`, `tree` or `sicks`: those are plausible element names after `click`.

### 3. Approximate matching (`Sources/NoHandsCore/PhoneticMatch.swift`, new)

`enum PhoneticKey`: a small in-house Metaphone-style encoder, no dependency. Per word: letters only; silent leads (`kn`, `gn`, `pn`, `wr`) lose their first letter; `ph` to F, `th` to T, `sh`/`ch`/`tch` and `j` and soft `g` to X, `ck`/`q`/hard `c`/`g`/`k` to K, `x` to KS; voicing and place pairs share a code (p/b P, t/d T, f/v F, s/z and soft c S, m/n N); `gh`, `h`, `w`, `y` and vowels drop, except a leading vowel (A); repeated codes inside a word collapse. A phrase key is its word keys joined with no separator, so a word-boundary shift (`scrolled own` / `scroll down`) gives the same key.

`enum NearMatch`: `best(heard:among:) -> NearMatch.Hit?` over candidates `(phrase, payload)`; each candidate's letters, key and word count are worked out once. For each candidate it computes `p`, the edit distance between phrase keys, and `e`, the edit distance between the letters with spaces removed. A candidate is close when:

- its letters number at least 4 (no near match for `up`, `tab`, `cut`, `end`), and
- `p == 0`, the same number of words, letter counts at most one apart and `e <= ceil(0.3 × letters)` (a homophone spelled differently: `rite click`), or `p <= 1` and `e <= 1` for 4 to 6 letters, `e <= 2` for 7 to 11, `e <= 3` for 12 or more, and
- the word counts differ by at most one.

Score `3p + e`. The best close candidate wins only when every other close candidate with a different payload (here: different actions) scores at least 2 more (synonyms such as `reload` and `refresh` are not rivals). The result carries the phrase, its score and the runner-up's score, so a later ticket can feed it several recognizer alternatives and weigh a confidence.

`CommandGrammar` calls it (`CommandGrammar+Near.swift`) after both exact passes fail, on the folded tokens, with these candidates: every global table key, the fixed pattern phrases (`scroll up|down|left|right`, `move up|down|left|right`, `move to center`, `skip ahead|forward|back|backward`, `volume up|down`, `turn it up|down`, `scroll to top|bottom`, `first tab`, `last tab`, `list tabs`), and the frontmost app's pack phrases (built-in packs worked out once). Destructive phrases stay in the set as rivals: when the closest phrase is one the rules below refuse, nothing runs, so `sent message` in Mail (closest to `send message`, which asks first) is not passed on to `sent messages`. A candidate that the heard words are the start of (`zoom` for `zoom in`) is dropped: the rest may still be coming. It also tries a number-slot form: when the words after a one- or two-word head parse as a number, the head is matched against `click`, `double click`, `right click`, `triple click`, `middle click`, `move to`, `zoom` (`klick 5`, `clik twelve`, `room 35`), and the corrected phrase runs through the rules.

Never approximated:

- a stop phrase (`StopWords.isStop`), and a transcript that ends on a function word (`the`, `to`, `and`, … from `UtteranceMerger.functionWords`);
- a whole-phrase match when the words hold a number (digits or a number word, not a homophone such as `to`): `volume up 11` is out of range, not `volume up`, and stays the model's;
- a candidate that is destructive or hard to undo: one that presses Return with any modifier, Control-M, Control-J, or Space without Command (Return is what Slack's asks-first `send` does, and Space presses the focused button; Command-Space for `spotlight` is fine), one whose actions equal those of any phrase refused here, in the front app or globally (Terminal's `cancel command` does what its `interrupt` does; hiding the overlay, which the global `cancel` also does, is exempt), any action `ShortcutGuard.blocked(_, goal: "")` refuses (command-W, command-Q, `close_app`, close or quit menu items); a phrase whose words name an irreversible verb (`IrreversibleGuard.namesVerb`: send, delete, remove, pay, …); a phrase with `close`, `quit`, `delete`, `remove`, `trash`, `clear`, `erase`, `empty`, `lock`, `kill`, `interrupt`, `archive`, `junk`, `mark`, `send`, `cancel`, `huddle` or `debugging`; any `Asks first` phrase (global or pack); actions that delete text or press Delete or Forward Delete, cut, lock the screen, empty the trash, close other tabs, change the mode, or hold the mouse button.

Dictation never reaches it: `ModeMachine` only calls `match` in command mode, and dictation keeps its own exact checks.

### 4. On-screen names (`LabelAssigner.swift` lookup, `TargetResolver.swift`)

`LabelAssigner.match(named:in:) -> NameMatch?` ranks visible elements by title (lowercased, diacritics folded, punctuation and a trailing `…` dropped):

1. exact title (first in walk order wins, as today);
2. near: `NearMatch` over the titles, same thresholds but `p <= 1` and `e <= 1` up to 8 letters (`sign in` never reaches `Sign up`); several elements with the same title count as one name. A title that names an irreversible verb or a word of the grammar's hard-word list (close, quit, delete, clear, …: `Send`, `Delete`, `Quit`), or a button hard to take back that the guards don't list (`Cancel`, `Replace`, `Overwrite`, `Reset`, `Leave`, `Block`, `Allow`, `Discard`, `Revert`, `Restart`, `Shut Down`, `Shutdown`, `Log Off`, `Sign Off`, `Uninstall`, `Merge`, `Sign Out`, `Log Out`, `Don't Save`), is never a near candidate;
3. prefix, then contains, only for a name of 3 or more characters (`click a` no longer clicks the first title with an `a`).

If the name ends in a role word (`button`, `link`, `field`, `checkbox`, `icon`) and nothing matched, it is tried again without it (`click the send button` finds `Send`).

`NameMatch` has the element, the tier (`exact`, `near`, `prefix`, `contains`) and `unique`. A near tier with two close titles is `unique == false`; it does not pick one, and the prefix and contains tiers still get their turn. `find(named:in:)` keeps its signature (the CLI, `MenuBarGuard` and the executor call it): it returns the element, except for a near match that is not unique (nil). `find(exactly:in:)` is unchanged.

`TargetResolver.element` uses `match(named:)` after the exact and ordinal steps: a unique hit clicks; an ambiguous near hit fails with `more than one element sounds like '<name>': say its label number`.

### 5. Stop phrases (`TaskGuards.swift`, `StopWords` only)

On top of today's phrases and the stop-words-plus-fillers rule:

- `stop` or `stopped`, after optional leading `um`, `uh`, `er`, `oh`, `no`, `wait`, `please`, `ok`, `okay`, `alright`, `all right`, `just`, `hey`, `so`, followed by up to three words from a short list: `doing`, `that`, `this`, `it`, `everything`, `all`, `right`, `now`, `there`, `please`, `the`, `task`, `stop`, `already`, `immediately`, `talking`, `moving` (`stop doing that`, `stop right now`, `stop everything`, `just stop`, `hey stop`, `stopped`).
- `no no no` (three or more `no` and nothing else).
- Any other word after `stop` gives it its own object, so `stop dictating`, `stop listening`, `stop the music`, `stop the timer` keep their meanings, and so does conversation (`it stopped working`, `stop by later`). Four or more words after `stop` is not a stop either (`stop it now and click save`).

The pipeline already releases a stop alone and never merges it; nothing there changes.

### 6. Short hold for a complete command on a command word (`UtteranceMerger.swift`, `AppConfig.swift`)

`danglingWords` splits into `functionWords` (the, a, to, and, … um, like, wait, actually) and `commandWords` (click, press, open, type, write, select, go, move, scroll, zoom, hit, tap, switch, show, hide, find, search). `isUnfinished` is unchanged. `hold(for:isComplete:)`:

- complete and ends on a command word (and does not start with `spell`): `completeWindowMs` (default 600);
- otherwise unfinished: `unfinishedWindowMs` (1500), so `delete the` (which the filler table parses) still waits for the rest;
- otherwise as today.

`UtteranceMerger.init(windowMs:unfinishedWindowMs:completeWindowMs:)` with the new argument defaulted, so the call sites in `NoHandsMac` (`VoicePipeline.swift`, `EndpointReplay.swift`) compile unchanged and get 600 ms. New config key `mergeWindowCompleteMs` (default 600, clamped to 0 through `mergeWindowUnfinishedMs`).

## Calls I made

- **Canonical form runs as a second pass, tidy as the first.** Folding hyphens and diacritics on every transcript would change typed payloads (`type well-known`, `type café`). Only the words the grammar never needs (hesitations, politeness at the ends) are dropped up front, and nothing after `type` or `spell`. Folding runs only when the exact pass failed, where the alternative was the model.
- **`left click` is `click`.** It is the most common way to say it and no phrase uses it today.
- **Bare chords parse** (`command s`). The ticket asks for `command plus s` and `Command-S`; the press rule already accepts the same chords after `press`, so the bare form adds no new reach. Added to the voice command table.
- **Approximate matching lives inside `match`,** not in a new call, so `ModeMachine` (not this ticket's file) and the merge buffer's completeness check get it unchanged. It is command mode only because only command mode calls `match`.
- **Mode changes and `hold click` are never approximated.** A wrong mode or a held button turns every following command into typing or a drag, which is hard to undo by voice.
- **The number-slot near match covers click, move to and zoom only** (`tab` has 3 letters, under the 4-letter floor). Those are the commands said most often with a number; names after `click` are not approximated in the head (the name lookup does its own near matching).
- **Homophones `free`, `tree` and `sicks` are left out** of `NumberWords`: they are plausible element names after `click`, and a number wins over a name there.
- **Short hold only on command words,** not every dangling word. `delete the` parses (filler table) and must not press Delete 600 ms into a pause. The ticket's "a complete command that ends in a dangling word" is read as the brief's list (`click`, `zoom`, `hide`, `find` and the like).
- **The new key is not passed by the app yet.** The brief forbids editing `VoicePipeline.swift` and `NoHandsMac`; the merger's default (600 ms) applies in the app, and `mergeWindowCompleteMs` is read by `AppConfig` and takes effect once those two call sites pass it (a one-line change each, left to the streaming ticket). `docs/configuration.md` says so.
- **Near names never reach an irreversible title.** "click sand" must not press Send; those titles need the exact name, a prefix or a number.
- **An ambiguous near name fails in `TargetResolver` with a hint** instead of guessing, but `find(named:)` still lets prefix and contains try, so names that matched before keep matching.
- **Destructive phrases are rivals, not just left out.** Leaving them out would pass a near miss of `close tab` or `send message` on to the next closest phrase; keeping them in and refusing when one is closest is safer and is what the destructive walk checks.
- **A number blocks the whole-phrase near match.** Out-of-range counts (`volume up 11`, `skip ahead 601 seconds`) are pinned to go to the model; dropping the number to reach `volume up` would be wrong.
- **`stop` + three words from a list, not any three words, and not `cancel` + three words.** Any word after `stop` (`stop the timer`, `stop youtube`) would turn requests the model handled into stops that, with no task running, do nothing; it would also make installed pack phrases such as `stop timer` reserved and drop their whole pack on load. "cancel the subscription" during a task is more likely a new request than a stop.

## Testing

Table-driven, one test per rule (Swift Testing, `Tests/NoHandsCoreTests`):

- `CommandMatchingTests` (new): canonical form (rows the old code got wrong: `Right-click.`, `Double-click.`, `Fullscreen.`, `Screen shot.`, `Back space.`, `Page-down.`, `Press Command-S.`, `command plus s`, `um, click save`, `okay go back please`); click phrasing (`click on save`, `click the save`, `click number five`, `click on 5`, `click on`); number homophones in a slot and not outside one; approximate matches by error class (voicing, place, vowel reduction, final-consonant loss, boundary shift, homophone) with their kind; approximate refusals (short phrases, ambiguity, stops, dangling ends, pattern-free long sentences); every documented phrase in the current tests keeps its action.
- A destructive walk: for every destructive global phrase and every built-in pack phrase that asks first or names close, quit, delete, trash, send, clear, empty, lock or interrupt, every one-edit neighbour (deletion, transposition, and a substitution or insertion of one letter of each sound class or a space) is matched, and no approximate match carries a destructive action or asks first.
- In the same file: pairs that must share a sound key and pairs that must not; `NearMatch` needs one clear winner (ties, synonyms, short phrases).
- `LabelAssignerTests`: the ranking table (exact, unique near, ambiguous near, irreversible title, short names, role word).
- `TargetResolverTests`: an ambiguous near name fails with the hint.
- `TaskGuardsTests`: the stop table, new stops and kept meanings.
- `UtteranceMergerTests`: the hold rule rewritten for the new rule (`click` complete waits 600 ms, `delete the` complete waits 1500 ms, `spell …` waits 1500 ms).
- `AppConfigTests`: the new key's default, decoding and clamp.
- `NumberWordsTests`: homophone rows.

`scripts/intent-eval*.json` are not edited. Manual (not run here: needs the microphone): say `right click`, `click on <name>`, `scrolled down` and `stop doing that` during a task in the app.
