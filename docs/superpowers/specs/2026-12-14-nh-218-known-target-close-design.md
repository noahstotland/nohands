# NH-218: Close commands on known targets; restore fast text deletions; wire the short hold

**Date:** 2026-12-14
**Status:** Shipped
**Shipped:** in PR #224, as specified
**Ticket:** [NH-218](https://github.com/noahstotland/nohands/issues/218)

## Goal

After NH-205 most commands still wait a full second of silence: `EndpointPolicy` gives `long` to every command that
names something ("click save", "open Safari", "menu save as", "switch to the youtube tab"), because the name might go
on. And NH-205 moved the
everyday text deletions ("backspace", "delete word", "delete that") from the early close to the full silence.

This change:

- closes a command that names something at the middle wait (`earlySilenceMs`) when the name is one complete, known
  thing: it is in a closed set of names NoHands already has at hand, and no other name in that set starts with it
  ("open safari" waits when Safari Technology Preview is installed);
- moves the text deletions that the app's undo reverses back to the middle wait;
- passes `mergeWindowCompleteMs` (NH-191) to the merge window in the app and the bench;
- fixes the six small items earlier tickets left open in the same files;
- lets each speech-bench clip carry its known targets, so the bench measures the new rule.

## What gets built

### Core (pure, unit tested)

1. **`NoHandsCore/KnownTargets.swift`** (new):
   - `KnownTargets` (`Sendable`): four optional sets of names, `elements` (visible element titles), `apps` (running
     and installed app names), `menus` (the titles of menu items a spoken `menu` command can press: items at every level that have no submenu, as `MenuMatch.firstMatch` picks its candidates; `KnownTargets.menuNames(_ entries:)`) and `tabs` (the
     front browser window's tab titles). `nil` means the set is not at hand. `KnownTargets.none` has none.
   - `KnownTargets.Names` (`Codable`): the same four lists as raw names, for the bench manifest;
     `KnownTargets(_ names:)`.
   - `KnownTargets.key(_ name:) -> String`: the form names are compared in, the one the click resolver already uses
     (`LabelAssigner.comparable`: lowercase, diacritics folded, every run of characters that are not letters or digits a
     word break, so "Save As…" is "save as").
   - `KnownTargets.named(_ actions:) -> (Family, String)?`: the family and spoken name of a command that names one
     thing: `click <name>` (any button and count) is `element`, `open <app>` is `app`, a spoken `menu <words>` (not a
     pack's exact menu step) is `menu`, `switch to the <name> tab` is `tab`. Anything else is nil (typing, search,
     sites, files, dictation).
   - `closes(_ actions:) -> Bool`: true only when the command names one thing, that family's set is at hand, the
     name is not one a near miss may never reach (`LabelAssigner.nearRefused`: a hard word from
     `CommandGrammar.hardWords` such as close, quit, delete, send, empty or lock, a guarded verb, or a title that can't be
     taken back such as Don't Save, Discard, Revert or Log out), and: for elements, apps and menus, the name's key is in the set and no other
     key starts with the name's key followed by a space (exact keys only: no prefix, near or contains match); for a tab,
     `TabMatch.best` finds an open tab, as the executor will (the word "tab" already ended the name, and spoken tab names
     are usually the start of a page title, so the prefix rule does not apply).
2. **`EndpointPolicy`**:
   - `wait(for:mode:frontmost:textFocused:known:)` gains `known: KnownTargets = .none`. In command mode, a parsed
     command that does not ask first, has no destructive action, is not a near miss (`GrammarMatch.kind`
     `.approximate`) and `known.closes(actions)` waits `middle`; this is checked before the "carries spoken text"
     rule that makes it `long`. Everything else is judged as before.
   - `isDestructive` no longer counts deletions the app's undo reverses: the Delete and Forward Delete keys with no
     modifier or only Option ("backspace", "delete", "delete that", "delete word", "press delete") and the unit
     deletes (`TextEdit.delete`: "delete the last sentence", "delete line"). They are now plain complete commands and
     wait `middle`. Command-Delete, Control-Delete, `deletePhrase` (names words), closing, quitting, locking, clearing a
     field and every phrase that asks first ("empty trash", a pack's "send message") keep `long`.
3. **`SpeechBench`**: `SpeechPhrase.known` and `SpeechCorpusEntry.known` (`KnownTargets.Names?`, additive, default
   nil), copied from phrase to manifest entry.

### Mac

4. **`NoHandsMac/KnownTargetSources.swift`** (new): `KnownTargetSources`, a `Sendable` holder the merge window reads
   off the main actor, filled off the audio path:
   - **Elements**: the executor's kept read (NH-204), its titles, stamp and screens, set through a new
     `ActionExecutor.onKeptRead` hook called whenever `keptRead` changes. `current()` serves them only when
     `KeptRead.mayServe` holds at that moment (same app in front and followed, nothing notified, no key press, click or
     scroll of the user's since the walk, same screens, at most 5 s old); otherwise `elements` is nil. The screens it
     compares with are read on the main actor at `start()` and when the displays change.
   - **Apps**: running regular apps' names (kept current from `NSWorkspace` launch and quit notices) and the names of
     installed apps (one scan of the same folders and Info.plist names `AXQuery.lookupApp` searches, in a detached task
     at `start()`). `apps` is nil until the installed scan is done, so a running-only list never closes "open safari"
     while Safari Technology Preview is installed.
   - **Menus and tabs**: the front app's menu items at every level (`KnownTargetSources.menuEntries`, a breadth-first
     walk like `AXMenuReader`'s, with its 0.1 s read timeout and a 2 s and 1500-item budget; a walk cut short or a read that
     fails gives no list), read in a detached task
     after a spoken menu command ran in that app, and the front browser window's tab titles (`browserWindows()`), read
     the same way after a tab command; kept per pid (dropped when the app quits). The first menu or tab command in an
     app waits as today; later ones in it may close early. The executor reads the menu or the tab strip again when it
     acts. A list gone stale (an item added since) can still close a name that a new item now extends; the executor
     then picks the item it would pick for those words.
   - `current() -> KnownTargets`.
5. **`VoicePipeline`**:
   - The merge window's `wait` closure passes `known: knownTargets.current()`.
   - Both `UtteranceMerger` inits pass `completeWindowMs: config.mergeWindowCompleteMs` (here and in
     `EndpointReplay`).
   - `setPacks` also hands the pack set to the task runner (and to a runner made later by a backend switch), so
     installed packs' guarded chords reach `IrreversibleGuard.held` in task steps (NH-210). `TaskRunner` gains
     `var packs: PackSet = .builtIns`, passed at its two `held` calls.
   - A near miss is logged: when the grammar's match for an executed phrase is `.approximate(phrase:)`, the utterance
     log's public outcome gets `near miss` and its private detail the phrase it matched; the command log entry's
     action says `(near miss of "<phrase>")`. The phrase is a grammar phrase, not the user's words (NH-191).
   - `partialHeard` skips a partial that `SelfEcho.isEcho` calls NoHands' own voice (the current spoken line): it
     neither cuts the speech nor stops the task. The full utterance then takes the normal path, where a stop still
     stops (NH-205).
   - A closed utterance the recognizer queue drops (past 8 waiting) tells the merge buffer the speech was abandoned,
     so a pending merge resumes its window and a `listening…` row a partial opened is cleared (NH-205).
   - `ASRJob.Kind` gains `abandoned`: `SpeechFrontEnd` queues it when the VAD ends speech too short to transcribe,
     instead of calling `merge.speechAbandoned()` directly. The recognizer loop handles it in order, after any partial
     still queued for that speech, so a queued partial can no longer reopen a `listening…` row after the abandon
     (NH-205). It is queued `normal`, not `keep` (`VoicePipeline.queuePriority`): when the queue is full it goes before
     a closed utterance, so noise never pushes a stop out, and a dropped one is still told to the merge buffer (a
     partial is always dropped first, so none is left to reopen the row).
   - In a macro, a model step the user took over ends the macro as `you took over`, not `stopped at step n of m`
     (NH-195): `runTask` notes a takeover from the `stop` closure `watchingForTakeover` calls only then.
6. **`EndpointReplay.run(..., known:)`**: `known: KnownTargets = .none` goes to the policy; the `abandoned` kind is
   not an open pass.

### CLI

7. **`speech-bench`** passes each entry's `known` to the replay. `scripts/speech-corpus.json` gives known targets to
   the click, open, menu and tab phrases, and adds two phrases that must still wait: "open safari" with Safari Technology
   Preview installed, and "click send".

### Docs

`docs/configuration.md` (what closes at which wait; `mergeWindowCompleteMs` now read), `docs/using-nohands.md`
(when it acts), `docs/cli.md` (the manifest's `known` field).

## Calls I made

- **"switch to <app>" is not a grammar command** (it goes to the model), so the app family covers `open <app>`.
- **A tab only has to name an open tab.** A tab name ends on the word "tab", and people say the start of a page title
  ("the youtube tab" for "YouTube - …"), so the elements' prefix rule would never close one. The tab family closes
  when `TabMatch` (equal title, title starting with the words, title holding every word; no fuzzy guess) finds a tab in
  the titles read after the last tab command in that browser.
- **A name a near miss may never reach never closes early**, even when known and unique ("click send", "menu
  empty trash", "click close", "click don't save"): the ticket keeps close, quit, lock, send and empty on the full wait,
  and `LabelAssigner.nearRefused` is the resolver's own list for the same purpose (hard words, guarded verbs, and titles
  that can't be taken back).
- **Several elements with the same title count as one name.** The name is complete either way; which one is clicked
  is the resolver's job, as today.
- **Element names come only from the executor's kept read, judged by NH-204's `KeptRead.mayServe` when the pause
  comes.** No walk on the audio path. With no kept read, or a stale one, "click save" waits as today. The executor
  publishes its kept read through a two-line `didSet` hook in `ActionExecutor.swift` (outside this ticket's files,
  additive).
- **Installed apps are scanned once per `start()`**; an app installed while NoHands listens is added when it launches.
  Without the scan, `apps` is nil and "open …" waits as today.
- **Menu and tab titles are read after a menu or tab command, not on every app switch.** A walk on each activation
  costs Accessibility calls into every app the user touches; reading after a command costs one walk where the user
  already uses menus or tabs. Menus are walked at every level, as the `menu` command searches them (2 s and 1500-item
  budget), tabs use the executor's own tab read (1.5 s budget), both in a detached task. The lists are not aged: the
  executor reads again when it acts, so a stale list cannot press an item the words do not name, though a menu item
  added since the read can make a shorter name close early and the executor then presses the shorter item.
- **Text deletions return to `middle` in command mode only.** In dictation, "scratch that" and "delete word" waited
  the full silence before NH-205 too (NH-205 as-built), and they stay there. "Delete the last sentence" and
  "delete line" join the four deletions the ticket names: the same undo reverses them, and before NH-205 they closed
  early too.
- **The deletions are no longer "held for safety"**, so the early pass's words are acted on at the early close, as
  before NH-205.
- **The own-voice check on a partial uses `SelfEcho.isEcho`**, the same backstop the full utterance gets. Unlike the
  full path, a stop phrase is not exempt on a partial: the partial path is only the early stop, and the full utterance
  still stops the task a moment later if the user really said it.
- **No new config key.** The known-target close is part of the policy's middle tier and is on whenever a set is at
  hand.

## Testing

Table tests, one per rule (`AGENTS.md` § Testing):

- `KnownTargetsTests`: unique exact target closes; a target that is a prefix of another does not; no set; a name not
  in the set; each family (element, app, menu, tab); a near-miss match and a hard-word name never close;
  the key folds case, punctuation and accents.
- `EndpointPolicyTests`: the text deletions wait `middle` and the destructive commands do not (rows changed and
  added); a known target turns "click save", "open notes", "menu save as" and a named tab from `long` to `middle`.
- `NoHandsMacTests`: `KnownTargetSources` serves the executor's kept read only while it is fresh (a notice, an app
  switch, age), and apps only after the installed scan; the recognizer loop clears the row of an abandoned speech
  after its queued partial; a dropped closed utterance clears the pending merge's wait; an echoed stop partial
  neither cuts the speech nor stops the task; installed packs reach the task runner; a near miss is in the command
  log; a macro step the user took over ends as `you took over`.

Manual (not run here: needs the microphone, Accessibility and a live app): say "show numbers" then "click <a button
name>" and see it act after about half a second; "open <app>" with and without a longer app name installed; "menu
<item>" twice in one app; "backspace" acts at the early close.

Bench: `scripts/make-speech-corpus.sh` on this branch's phrase list, then `speech-bench` on `origin/main` and on this
branch, same corpus; the command set's endpoint and time to action (p50, p95), accuracy and false accepts in the PR.
