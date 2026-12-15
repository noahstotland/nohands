# As-built: Act on speech sooner: partial transcripts, endpoint by command, instant stop

**Shipped:** in PR #211
**Ticket:** NH-205
**Spec:** [2026-12-14-nh-205-fast-endpoint-design.md](../specs/2026-12-14-nh-205-fast-endpoint-design.md)

## Differs from the spec

- **A command held for safety acts on the early pass's words.** A destructive or confirm command waits `long`, as
  the spec says. The first build then decoded the whole clip, closing silence included, and the bench showed one
  regression: "close window" came back as "Closed window." and went to the model. As shipped, the early pass's
  words are kept (`EndpointPolicy.isHeldForSafety`, `MergeBuffer.isHeldForSafety`), and at the full close, when no
  voice came after the early close (`EarlyCloseLedger.silentAfter`), the pipeline acts on those words without a
  second decode. When the speaker went on, the full pass decodes everything as before. Trimming the full pass to
  the voiced end instead was tried and made accuracy worse (79.8%), so it was reverted.
- **The instant stop is stricter than the spec's rule.** Outside a pause the whole newest partial must be stable
  (the last two partials agree on all of it), not only its stable words: `StopWords` treats "the" as filler, so
  "stop the", the start of "stop the music", is a stop phrase and would have stopped a task on the first decode
  that heard it. Two decodes that both end on "stop the" (a hesitation of 150 to 250 ms), or a pause after it, still
  stop a task, as a pause did before at the 350 ms early close; NH-191's longer stop forms ("stop all the …",
  "just stop the …") behave the same way.
- **With no task, a stop partial only cuts NoHands' speech.** The spec had it take over the row and absorb the stop
  utterance. As shipped the utterance still runs as usual when it ends, so "cancel" said over speech still hides the
  numbers and closes a file list.
- **The absorb window:** after a stop partial cancels a task, the next utterance ends the window whatever it is. It
  is absorbed only when it is a stop phrase heard within 5 s (`fastStopWindow`), whether or not the task is still
  unwinding, so the stop shows on one row.
- **Partials run in the first 4 s of an utterance** (the ledger's early limit, `maxEarlySeconds`). Longer speech
  shows its words when it ends, and a stop said in it takes the normal path.
- **`partialTranscripts: false` also keeps early passes out of the HUD and the instant stop**, so it is the old
  endpointing plus the policy and the new queues.
- **A close or quit through a menu item** (the Finder pack's "close window", "menu quit …") is not in
  `isDestructive`; it already waits `long` because a menu item carries spoken text.
- **The number probe in `EndpointPolicy.extends` counts only continuations that carry no spoken text.** "go to
  sleep five" parses as opening a site, which would have made "go to sleep" wait `middle`. Number words that
  combine also count: "scroll up five five" reads as 55, so "scroll up five" waits `middle` (the bench shows it
  unchanged); "scroll down ten" is `short`.
- **`runASR` takes a `PipelineQueue<ASRJob>`**, not `some AsyncSequence`: `AsyncSequence.Failure` needs macOS 15
  and the package targets macOS 14.
- **`EndpointReplay` times a held command at the full close**, the time it acts, not at the early close.
- **Small edit outside the owned files:** `Sources/nohands-cli/main.swift` gains `[--partials on|off]` in the usage
  line. (The `extends` check reads `CommandGrammar.packs` and `CommandGrammar.exact`, which NH-191 made internal.)
- **In dictation, deletes, selections and edits that name words wait the full silence** (`EndpointPolicy`, dictation branch):
  the spec let every dictation command close at `middle`. As shipped only the escape phrases, moves to the start or end
  of the line or document, and case changes do ("stop dictating", "command mode", "go to the end of the line",
  "capitalize that"); "scratch that", "delete word", "delete that", selections ("select the line": the words after
  it would be typed over it), "go before/after …" and "replace … with …" wait `long`.
- **The recognizer queue drops a closed utterance only past 8 waiting** (`BoundedQueue.hardLimit`), logged and
  shown in the HUD as `skipped (busy)`; the spec kept every closed utterance. The transcript queue holds 2, as on
  `main`, not 4.
- **On NH-191's API, a near miss never closes on the short pause.** NH-191 landed during this work. A command its
  approximate pass matched (`GrammarMatch.kind == .approximate`, such as "hide grit" for "hide grid") waits
  `middle` at most, so more audio can still correct the word.

## Bench

`scripts/make-speech-corpus.sh` (470 synthetic files), then `nohands-cli speech-bench` with the default config,
`--mode fast`, on `main` at c541fa4 (NH-191 included) and on this branch at 756caed (that `main` merged in). Same
corpus, same machine, run one after the other. Other agents' builds ran on this Mac during the runs, so
wall-clock figures (to action, recognizer) are noisy. The endpoint figures are audio time, so compare those
first.

**Short-command set** (46 files: every stop file, plus every command whose correct action is only easy to undo:
scroll, show numbers or grid, pointer moves, mode switches; ms from end of speech):

| Build | Files | Accuracy | False accepts | Endpoint p50 | Endpoint p95 | To action p50 | To action p95 |
|---|---|---|---|---|---|---|---|
| main c541fa4 | 46 | 89.1% | 0 | 536 | 1339 | 581 | 1839 |
| this branch, partials on | 46 | 89.1% | 0 | 444 | 1319 | 473 | 1829 |
| this branch, partials off¹ | 46 | 89.1% | 0 | 526 | 1319 | 555 | 1830 |

¹ Run at 1bbe037. The security fixes after it change no close in this set.

21 of the 46 files act more than 100 ms sooner, and none act later. Examples, ms to action, before → after (two
voices each):

- "show numbers": 489 → 165 and 484 → 289
- "scroll down ten": 584 → 258 and 539 → 281
- "move to twelve": 323 → 129 and 408 → 277
- "stop it": 582 → 244 and 521 → 248
- "go to sleep": 544 → 221

On the other files the early close still comes first. Examples are "stop" alone, "scroll up five" and "wake up",
which waits `long` because it is said in sleep mode.

**Whole corpus:**

| Set | Files | Before: accuracy | FA | endpoint p50 | total p50 | total p95 | After: accuracy | FA | endpoint p50 | total p50 | total p95 |
|---|---|---|---|---|---|---|---|---|---|---|---|
| all | 470 | 82.1% | 7 | 1152 | 1631 | 1931 | 82.1% | 7 | 1156 | 1622 | 1929 |
| command | 314 | 78.7% | 0 | 1098 | 1165 | 1926 | 78.7% | 0 | 1104 | 1176 | 1924 |
| stop | 18 | 72.2% | 0 | 556 | 602 | 1850 | 72.2% | 0 | 534 | 562 | 1840 |
| dictation | 30 | 83.3% | 0 | 1196 | 1752 | 1987 | 83.3% | 0 | 1196 | 1730 | 1973 |
| model | 40 | 100.0% | 0 | 1252 | 1792 | 1920 | 100.0% | 0 | 1252 | 1787 | 1916 |
| nothing | 68 | 89.7% | 7 | 1204 | 1741 | 1891 | 89.7% | 7 | 1204 | 1728 | 1888 |
| family: overlay | 14 | 92.9% | 0 | 524 | 555 | 2663 | 92.9% | 0 | 480 | 509 | 2658 |
| family: mode | 8 | 75.0% | 0 | 856 | 1141 | 1802 | 75.0% | 0 | 1180 | 1487 | 1795 |
| family: scroll and find | 12 | 91.7% | 0 | 548 | 582 | 1351 | 91.7% | 0 | 510 | 540 | 1348 |
| family: app and window | 20 | 70.0% | 0 | 516 | 549 | 1880 | 70.0% | 0 | 552 | 580 | 1877 |
| family: text edit | 20 | 95.0% | 0 | 456 | 489 | 1858 | 95.0% | 0 | 518 | 547 | 1857 |

No file's verdict changed across the 470 files. Accuracy and false accepts are the same as on `main`.

- **Slower on purpose.** Destructive and confirm commands now wait `long`, which adds about 730 ms. Examples:
  - "close window": 509 → 1244
  - "empty the trash": 593 → 1316
  - "delete the last sentence": 458 → 1192
  - "close the other tabs": 395 → 1120
  - "backspace": 327 → 1064
  - "lock screen": 544 → 1280
  - "delete that": 549 → 1284

  These account for the mode, app-and-window and text-edit rises in the table above.
- **Dictation escapes close at `middle`.** Before, they waited `long`. Examples:
  - "command mode": 1224 → 444
  - "stop dictating": 1393 → 620

  "delete word" and "scratch that" wait `long`, as on `main`.
- **Fast stop (task running):** p50 108 ms and p95 893 ms after the end of speech, on 14 of the 18 stop files. On
  the other four, no partial was a stop phrase. With `--partials off` there is no instant stop, and the stop files'
  p50 is 565 ms through the normal path (run at 1bbe037).
- **Recognizer:** with partials on, the real-time factor is 0.089, because each clip is decoded several times. With
  partials off it is 0.015. The recognizer p50 per final pass is 29 to 30 ms either way.
- An earlier run against `main` at c9486db, before NH-191, gave the same picture: 80.6% accuracy and 6/68 false
  accepts on both builds, and the short-command set's to-action p50 went from 573 to 474 ms.
