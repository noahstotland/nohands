# NH-228: Close complete commands sooner: pack commands, optional arguments, a learned end-of-utterance signal

**Date:** 2026-12-14
**Status:** Shipped
**Shipped:** in PR #230, with differences: [as-built](../as-built/2026-12-14-nh-228-close-sooner.md)
**Ticket:** [NH-228](https://github.com/noahstotland/nohands/issues/228)

## Goal

After NH-218, 98 of the 250 commands the speech benchmark gets right still wait 1000 ms or more after the last word,
because silence length and the words are the only evidence the app uses that the user has finished. This change:

- classes app-pack commands by what their action does, and lets the benchmark see the front app it already lists;
- closes complete, easy-to-undo commands whose only continuation is an optional number or argument ("volume up",
  "right click", "zoom in", "play") at the middle wait, and holds them in the merge window so a continuation said in
  time joins them and the command runs once, with the argument;
- closes a known site name ("open youtube") like a known app name;
- measures FluidAudio's end-of-utterance model (`StreamingEouAsrManager`, Parakeet EOU 120M) beside the silence rule,
  and lets it shorten the wait of complete commands and task requests, never below the short wait, never for a
  destructive command, never in dictation, behind a config key;
- reports cut-offs in the benchmark.

## Why every pack phrase waits long today

Two causes, both found by reading the code and confirmed on the bench (see Testing):

1. **The benchmark never tells the policy the front app.** `EndpointReplay.run` builds its merge buffer with
   `policy.wait(for:mode:known:)` and no `frontmost`, so a pack phrase does not parse and waits `long` as an unknown
   phrase. The live app passes `FrontmostApp.shared.bundleID`, so the bench's 25/25 overstates the app. The manifest
   already carries the front app per pack clip (`app`); the replay drops it.
2. **A pack's menu step counts as spoken text.** `Action.carriesSpokenText` is true for every `.menuItem`, so a pack
   phrase that presses a menu item by its fixed title ("sent", "make alias", "put back") waits `long` in the app too,
   as if the title were still being said. A pack's key chords are already `middle` in the app.

## What gets built

### Core (pure, unit tested)

1. **`EndpointPolicy`** (`Sources/NoHandsCore/EndpointPolicy.swift`):
   - **Pack commands.** A grammar hit from the front app's pack (`GrammarMatch.bundleID != nil`) is classed by its
     actions. A pack's menu step names a fixed title, so it no longer counts as spoken text. It is destructive
     (`isDestructive(_:frontmost:)`, below) when the title closes, quits or names a guarded verb; a chord is
     destructive when it is one of NH-210's guarded chords for the front app (`ShortcutGuard.heldVerb` with no goal
     words, built-in rows and the packs' own rows) or already destructive by `isDestructive(_:)` (command-W,
     command-Q, command-Delete). Destructive and asking-first pack phrases keep the full wait and act on the early
     pass's words (`isHeldForSafety`, as for global ones). Every other complete pack phrase waits `middle`. A typing
     lead ("jump to general") still carries the name and waits `long`.
   - **`isDestructive(_ action:, frontmost:) -> Bool`** (new, instance): `isDestructive(_:)`, plus a chord
     `ShortcutGuard.heldVerb` holds in the front app (sends, deletes, empties the Trash), plus a menu item whose
     leaf title holds a close, quit or shut word (`ShortcutGuard`'s title words) or names an `IrreversibleGuard`
     verb or the word "trash" (`IrreversibleGuard.namesVerb`), plus a guarded chord's menu form
     (`GuardedChord.menuNamed`, through `heldVerb`). The policy uses it for every hit, global and pack.
   - **Optional continuations** (`takesOptionalContinuation(_ transcript:, mode:, frontmost:) -> Bool`, new): in
     command mode, a parsed command that does not ask first, is not destructive, is not a near miss, does not start
     with "spell" or "rewrite", and is one of:
     - a phrase that ends on a command word (`UtteranceMerger.endsOnCommandWord`: "click", "right click", "hide",
       "scroll", "find") and carries no spoken text;
     - a phrase that is a whole global or front-app pack table key ending on a function word ("zoom in");
     - a command whose only spoken payload is a number or an argument: a volume step or level (not mute),
       `media(.play)`, `media(.skip)`.
     Such a phrase waits `middle` (today: `long`, as unfinished or as carrying spoken text).
   - **End-of-turn rule** (`closesOnEndOfTurn(_ transcript:, mode:, frontmost:, textFocused:) -> Bool`, new): true
     when the end-of-utterance model may close the utterance at the short pause or the early close. Only in command
     mode; never for a stop phrase (it is already `short`), stray speech with the attention word on, a phrase that
     ends on a function word or starts with "spell", a near miss, or a destructive or asking-first command. True for
     every other parsed command and macro name, and for a phrase the grammar does not parse (a task request for the
     model).
2. **`KnownTargets.closesSite(_ phrase:, actions:) -> Bool`** (new, static): a command that opens a site in the
   default browser (`openURL` with no app) closes at the middle wait when the words after "open" or "go to" are a
   key of `WebAddress.knownSites` and no other key starts with them and a space ("open youtube" closes, "open
   google" waits: "google maps" exists). The site list is always at hand. The policy checks it next to
   `known.closes`, with the same exclusions (asks first, destructive, near miss).
3. **`AppConfig.endOfTurnModel`** (Bool): turns the end-of-utterance model on. Ignored when `partialTranscripts` is
   false. The default is set by the measurement (Calls I made): on only when the bench shows no rise in cut-offs and
   no loss in accuracy or false accepts.
4. **`SpeechBench`**: `SpeechResult` gains `cutOff` (Bool) and `endOfTurnMs` (Double?, additive, default nil);
   `SpeechTally` counts cut-offs and correct commands whose endpoint is 1000 ms or more (`slowCommands`).
   `SpeechBench.endOfTurnRows(_:)` groups the end-of-turn measurement by expectation class: files, how often it
   fired before the true end of speech, and, when it fired after, the time it would save against the measured close
   (p50 and p95).

### Mac

5. **`MergeBuffer`** (merge window only):
   - takes `optional: (String, Mode) -> Bool` (the policy's `takesOptionalContinuation`) and
     `endOfTurn: (String, Mode) -> Bool` (the policy's `closesOnEndOfTurn`), both defaulting to false;
   - `pauseTranscript` and `earlyTranscript` gain `endOfTurn: Bool = false`: when the model marked the end and the
     rule allows it, the words are accepted though the policy's wait is longer;
   - a transcript accepted at a pause or the early close that takes an optional continuation is held for
     `mergeWindowCompleteMs`; at the full close its hold is today's capped at `mergeWindowCompleteMs` ("zoom in" no
     longer waits the unfinished window);
   - `partial(_:)` with something pending marks speech as active again (as `speechStarted` does), so a continuation
     inside the same VAD segment (the VAD does not report a new start) keeps the pending command from running until
     its words arrive and merge. This is what makes "volume up … five" run once, as "volume up five".
6. **`EndOfTurnModel.swift`** (new): `EndOfTurnModel`, an actor around `StreamingEouAsrManager` (160 ms chunks,
   debounce 0, so the first end-of-utterance token with no new words counts). `load()` downloads (first run) and
   loads the model; `feed(_ samples:) async -> Bool` feeds 16 kHz audio and says whether the model has marked the
   end since the last `reset()`. `EndOfTurnFeed`, a small struct used by the pipeline and the replay: for each
   recognizer job of an open utterance it feeds the model the segment's audio not yet fed (the job's segment holds
   the utterance from its start), resets at each closed or abandoned utterance, and tags `pause` and `early` jobs
   with `endOfTurn`. With no model, nothing is fed and no job is tagged.
7. **`VoicePipeline`** (endpoint stage): `ASRJob` gains `endOfTurn: Bool = false`; `runASR` passes it to
   `pauseTranscript` and `earlyTranscript`. `start` builds the merge buffer with the two new closures, and, when
   `endOfTurnModel` and `partialTranscripts` are on, loads the model in the background; the audio loop uses it once
   loaded. A failed load is logged once and the app endpoints as today.
8. **`EndpointReplay`**: `run` gains `frontmost: String?` (passed to the policy and the completeness check) and
   `endOfTurn: EndOfTurnModel?` (the same feed as the app). The report gains `cutOff`: an accepted close before the
   true end of speech, or more than one released utterance.

### CLI

9. **`speech-bench`**: passes each clip's `app` to the replay; `--end-of-turn on|off` (default: the config's
   `endOfTurnModel`). With the model loaded it also feeds each clip alone to a fresh model and records when it first
   marks the end (`endOfTurnMs`, from the true end of speech), for the side-by-side table. Prints cut-offs, slow
   commands (endpoint 1000 ms or more) and the end-of-turn table.

### Docs

`docs/configuration.md` (the new key), `docs/using-nohands.md` (pack commands, optional continuations, the
end-of-utterance model), `docs/cli.md` (the flag and the new lines).

## Calls I made

- **The bench fix is the bench, not the policy.** The app already passes the front app; the bench's 25/25 slow pack
  phrases are mostly the replay dropping `entry.app`. Fixing that is required to measure anything about packs.
- **Pack phrases close at `middle`, not `short`.** `short` stays for scrolling, pointer steps, overlays and modes;
  a pack chord presses a key in someone else's app, and 150 ms more is a small price for one more early-pass check.
- **Destructive is decided by NH-210's guard tables and the irreversible guard's verbs**, as the brief says, so a
  new guarded chord or verb changes the endpoint too. "Clear scrollback" is not on those lists and closes at
  `middle`.
- **Optional continuations are held for `mergeWindowCompleteMs`** (600 ms, the existing key for "click … save"),
  not a new key. The command has not run while it is held: `MergeBuffer` emits only when the hold runs out. A
  continuation inside the same VAD segment is caught by the partial pass that hears it. Plain "click" is included
  with "right click" and "double click": closing sooner does not change what it presses, only when, and the hold
  still catches "click … save".
- **Destructive commands never take the optional-continuation rule or the end-of-turn rule.**
- **The end-of-utterance model is fed per utterance from the jobs' segments, not every microphone piece.** The
  job's segment holds the utterance from its start, so the model hears the whole utterance and no audio between
  utterances (no cost while nobody speaks). It only judges `pause` and `early` passes, which run within the first
  4 s of an utterance (the ledger's early limit), so longer task requests get no benefit; lifting that limit is
  out of scope.
- **The end-of-turn rule shortens the endpoint, not the merge hold.** A task request closed on the model still
  waits the merge window (500 ms) before going to the model, and an optional continuation still waits its hold, so
  a cut-off can still be joined. Complete commands have no hold today and get none.
- **Debounce 0.** FluidAudio's default debounce (1280 ms) is longer than today's full silence; the rule's own floor
  is the short pause, since the model is only asked at the short pause and the early close.
- **Synthetic voices are not people.** `say` voices have clean phrase-final prosody and no hesitations, so the
  bench is a best case for the model. The PR says so.

## Testing

Table tests, one per rule (`AGENTS.md` § Testing):

- `EndpointPolicyTests`: pack phrases by class (chord `middle`; a guarded chord, a close or quit menu title and a
  confirm phrase `long` and held; a menu step `middle`; a typing lead `long`); optional continuations ("volume up",
  "right click", "zoom in", "play", "skip back" `middle`; "delete the", "spell", "close tab" not); the end-of-turn
  rule by class, mode and destructive; known sites.
- `MergeBufferTests`: an optional continuation accepted early is held and, with a continuation heard inside the
  hold (partial, then the full pass), emits once with the argument; without one it emits once after the hold; an
  end-of-turn early pass releases a task request that would otherwise wait, and never a destructive one.
- `AppConfigTests`: the new key's default and parsing.
- `SpeechBenchTests`: cut-off and slow-command counts; the end-of-turn rows.

Manual (not run here: needs the microphone and a running app): say "volume up", pause, "five" and see one change of
five; say "new tab" in Chrome and see it act at the early close; with `endOfTurnModel` on, say a task request and
see it go to the model sooner.

Bench: `scripts/make-speech-corpus.sh` once, then `speech-bench` on `origin/main` and on this branch, same corpus,
with and without the end-of-utterance model; the tables in the PR and the as-built.
