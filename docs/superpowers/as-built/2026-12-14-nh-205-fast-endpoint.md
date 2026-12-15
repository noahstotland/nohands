# As-built: Act on speech sooner: partial transcripts, endpoint by command, instant stop

**Shipped:** in PR #PRNUM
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
- **The fast stop absorbs the full "stop" utterance for 5 s**, not until the next utterance: the flag is a time
  (`stoppedFromPartial`), it absorbs only a stop phrase, and when a task is still unwinding the stop goes through
  `busy()` as before rather than being dropped.
- **The number probe in `EndpointPolicy.extends` counts only continuations that carry no spoken text.** "go to
  sleep five" parses as opening a site, which would have made "go to sleep" wait `middle`. Number words that
  combine also count: "scroll up five five" reads as 55, so "scroll up five" waits `middle` (the bench shows it
  unchanged); "scroll down ten" is `short`.
- **`runASR` takes a `PipelineQueue<ASRJob>`**, not `some AsyncSequence`: `AsyncSequence.Failure` needs macOS 15
  and the package targets macOS 14.
- **`EndpointReplay` times a held command at the full close**, the time it acts, not at the early close.
- **Small edits outside the owned files:** `CommandGrammar.packs` and `CommandGrammar.exact` are no longer
  private (the same change NH-191 makes), for the `extends` check; `Sources/nohands-cli/main.swift` gains
  `[--partials on|off]` in the usage line.

## Bench

`scripts/make-speech-corpus.sh` (470 synthetic files), then `nohands-cli speech-bench` with the default config on
`main` at c9486db and on this branch, same corpus, same machine, `--mode fast`. Other agents' builds ran on this
Mac during both runs, so wall-clock figures (total, recognizer) are noisy; the endpoint figures are audio time and
compare first.

**Short-command set** (46 files: every stop file and every command whose correct action is only easy to undo:
scroll, show numbers or grid, pointer moves, mode switches; ms from end of speech):

| Build | Files | Accuracy | False accepts | Endpoint p50 | Endpoint p95 | To action p50 | To action p95 |
|---|---|---|---|---|---|---|---|
| main c9486db | 46 | 89.1% | 0 | 536 | 1339 | 573 | 1866 |
| this branch, partials on | 46 | 89.1% | 0 | 444 | 1319 | 473 | 1863 |
| this branch, partials off | 46 | 89.1% | 0 | 526 | 1319 | 556 | 1867 |

21 of the 46 files act more than 100 ms sooner, none later. Examples (two voices each, ms to action, before →
after): "show numbers" 493 → 290 and 488 → 166, "scroll down ten" 541 → 282 and 582 → 258, "move to twelve" 409 →
278 and 324 → 130, "stop it" 504 → 248 and 564 → 244. On the other files the early close still comes first ("stop"
alone, "scroll up five").

**Whole corpus:**

| Set | Files | Before: accuracy | FA | endpoint p50 | total p50 | total p95 | After: accuracy | FA | endpoint p50 | total p50 | total p95 |
|---|---|---|---|---|---|---|---|---|---|---|---|
| all | 470 | 80.6% | 6 | 1158 | 1633 | 1994 | 80.6% | 6 | 1164 | 1634 | 1996 |
| command | 314 | 76.1% | 0 | 1104 | 1186 | 2640 | 76.1% | 0 | 1104 | 1199 | 2634 |
| stop | 18 | 72.2% | 0 | 556 | 590 | 1841 | 72.2% | 0 | 534 | 562 | 1839 |
| dictation | 30 | 83.3% | 0 | 1196 | 1739 | 1979 | 83.3% | 0 | 1196 | 1729 | 1972 |
| model | 40 | 100.0% | 0 | 1252 | 1788 | 1918 | 100.0% | 0 | 1252 | 1788 | 1915 |
| nothing | 68 | 91.2% | 6 | 1206 | 1735 | 1885 | 91.2% | 6 | 1206 | 1738 | 1887 |
| family: overlay | 14 | 92.9% | 0 | 524 | 554 | 2831 | 92.9% | 0 | 480 | 510 | 2829 |
| family: mode | 8 | 75.0% | 0 | 856 | 1137 | 1793 | 75.0% | 0 | 1180 | 1488 | 1796 |
| family: scroll and find | 12 | 91.7% | 0 | 548 | 581 | 1351 | 91.7% | 0 | 510 | 540 | 1348 |
| family: app and window | 20 | 70.0% | 0 | 536 | 566 | 1879 | 70.0% | 0 | 616 | 644 | 1877 |
| family: text edit | 20 | 95.0% | 0 | 456 | 486 | 1852 | 95.0% | 0 | 518 | 547 | 1852 |

0 verdict changes across the 470 files. Accuracy and false accepts are the same.

- **Slower on purpose:** destructive and confirm commands now wait `long`: "close window" 506 → 1244, "empty the
  trash" 581 → 1316, "delete the last sentence" 455 → 1192, "close the other tabs" 418 → 1156, "backspace" 325 →
  1064, "lock screen" 543 → 1280, "delete that" 546 → 1284. That is the mode and app-and-window rise above.
- **Dictation commands close at `middle`**, where they used to wait `long` in command mode: "command mode" 1213 →
  445, "stop dictating" 1400 → 622, "delete word" 1134 → 365, "scratch that" 1253 → 484.
- **Fast stop (task running):** p50 57 ms, p95 892 ms after the end of speech, on 14 of the 18 stop files (on the
  other four no partial was a stop phrase). With `--partials off` the stop takes the normal path: p50
  526 ms, p95 685 ms on 12 of 18.
- Recognizer real-time factor 0.090 with partials on (each clip is decoded several times), 0.015 off; the
  recognizer p50 per final pass is 30 ms either way.
