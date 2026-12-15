# As-built: Close complete commands sooner: pack commands, optional arguments, a learned end-of-utterance signal

**Shipped:** in PR #230
**Ticket:** NH-228
**Spec:** [2026-12-14-nh-228-close-sooner-design.md](../specs/2026-12-14-nh-228-close-sooner-design.md)

## Differs from the spec

- **`endOfTurnModel` defaults to `true`.** The spec left the default to the measurement: on only with no rise in
  cut-offs and no loss in accuracy or false accepts. The bench showed 0 cut-offs, accuracy 83.1% → 83.5% and false
  accepts 7 → 6 of 68 (below), so it ships on. The first launch downloads the model (about 215 MB, FluidAudio's cache);
  until it has loaded, or if it can't, the waits are by silence only.
- **The model keeps hearing the open utterance, and one pass is added when it marks the end late.** The spec fed the
  model only from the recognizer jobs and let it judge only the `pause` and `early` passes. The first run showed it
  marks the end 400 to 900 ms after speech (p50), after both passes have gone by, so task requests gained almost
  nothing (1773 → 1722 ms). As shipped, `EndOfTurnFeed.step(_:piece:)` starts an utterance from its first job's
  segment, then feeds every microphone piece until the utterance closes, and when the model marks the end after the
  pause or early pass went by, adds one `pause` pass over the audio so far (the latest partial or pause segment plus
  the pieces since), tagged as the end of the turn.
- **The added pass runs only while it lands at least half a second before the full silence** (`silenceMs − 500` after
  the latest partial or pause pass). On the first try one "scroll up five" was marked 1032 ms after the speech, just
  before the full close, decoded over a different window as "Scroll at five" and went to the model. Later than that
  the pass saves little and decodes the speech a second time.
- **A command closed on the model alone keeps the complete hold.** When the words would have waited the full silence
  (`long`) and parse as a command ("type hello world", "search for …"), they are held `mergeWindowCompleteMs` before
  they act, so speech that goes on can still join them. A request for the model keeps its `mergeWindowMs` hold, as the
  spec said.
- **`speech-bench --end-of-turn` takes `measure` as well as `on` and `off`.** `measure` loads the model only for the
  side-by-side table, so its "saved" column is against the silence rule alone; with `on` it is against that run's own
  close.
- **`Sources/nohands-cli/main.swift`** (outside the ticket's files): the usage line gains `[--end-of-turn on|off|measure]`.
- **FluidAudio logs one `E5RT ... zero shape error` line while it compiles the model.** The model loads and works;
  the line comes from inside FluidAudio's load, before any audio is fed.

## Bench

`scripts/make-speech-corpus.sh` once (474 synthetic files: seven `say` voices, three rates, clean and 20, 10 and 5 dB
noise), then `nohands-cli speech-bench --mode fast` with the default config on the same corpus: `main` at a21d4f7, this
branch at 4ebe42f with `--end-of-turn off` (b1 binary, the silence rule only) and `--end-of-turn on` (the shipped
default). Other agents' builds ran on this Mac during the runs, so wall-clock parts (recognizer, hold) are noisy; the
endpoint is audio time.

| Build | Files | Accuracy | False accepts | Correct commands waiting ≥ 1000 ms | Cut-offs | Endpoint p50 | To action p50 | To action p95 |
|---|---|---|---|---|---|---|---|---|
| main a21d4f7 | 474 | 83.1% | 7/68 | 98/250 | 0 | 1148 | 1604 | 1931 |
| branch, model off | 474 | 83.3% | 7/68 | 55/251 | 0 | 1104 | 1251 | 1886 |
| branch, model on (default) | 474 | 83.5% | 6/68 | 44/251 | 0 | 552 | 1028 | 1885 |
| the same after merging NH-227 (68d4566) | 474 | 83.5% | 6/68 | 44/251 | 0 | 552 | 1025 | 1887 |

Commands and task requests, ms from the end of speech to action:

| Set | main p50 / p95 | model off p50 / p95 | model on p50 / p95 |
|---|---|---|---|
| commands (318 files) | 1140 / 1964 | 586 / 1875 | 594 / 1872 |
| task requests (40 files) | 1765 / 1907 | 1773 / 1904 | 1568 / 1892 |

By family (correct commands waiting ≥ 1000 ms / correct; to-action p50):

| Family | main | model off | model on |
|---|---|---|---|
| per app | 25/25, 1758 | 4/25, 507 | 3/25, 502 |
| volume | 6/9, 1261 | 0/9, 1100 | 0/9, 1022 |
| site and search | 8/8, 1247 | 7/8, 1168 | 5/8, 1160 |
| click and numbers | 10/20, 601 | 6/21, 973 | 5/21, 966 |
| overlay | 3/11, 536 | 0/11, 538 | 0/11, 540 |
| media | 4/16, 528 | 2/16, 525 | 2/16, 491 |
| rewrite | 3/3, 1699 | 3/3, 1694 | 2/3, 1691 |
| text edit | 6/19, 459 | 6/19, 454 | 4/19, 455 |

- **Pack phrases:** 21 of the 25 now close at the early close (about 1270 ms sooner each: no full silence, no merge
  hold); the four left are early passes that heard something else.
- **Optional continuations** stop listening at the early close and then wait the 600 ms hold: "zoom in", "do not
  disturb on" and "spoken feedback on" act about 1.7 s sooner (they used to wait the unfinished window), "right click",
  "double click", "hide" and "find" about 770 ms sooner, volume and media about 165 ms sooner. "Click and numbers"
  p50 rises because the bare "click" that `main` missed is now correct and counted.
- **No command acted more than 150 ms later** with the model off. With it on, two did: "open safari" (+274 ms) and
  "type see you at five" (+210 ms), closed on the model's mark at 956 and 848 ms and then held 600 ms so a
  continuation could join them, where the silence rule acted at about 1250 ms with no hold. That hold is the price of
  closing a command that takes your words on the model alone. Verdicts: one file went from missed to correct
  ("click"); with the model on, one distractor ("copy that", heard "Can't be that.") went to the model instead of
  running a command.

**The end-of-utterance model beside the silence rule** (`--end-of-turn measure`: each file fed alone to a fresh model;
"before the end": it marked the end before the true end of speech, a cut-off had the app acted on it; "saved": the
silence rule's close minus the mark, never below the short pause, on files it marked after the end):

| Class | Files | Marked the end | Before the end | Mark after the end p50 / p95 | Saved p50 / p95 |
|---|---|---|---|---|---|
| command | 318 | 233 | 1 | 908 / 2216 | 0 / 768 |
| task request | 40 | 37 | 0 | 576 / 2208 | 640 / 1052 |
| stop | 18 | 11 | 1 | 828 / 2260 | 0 / 960 |
| dictation | 30 | 26 | 0 | 496 / 1276 | 768 / 960 |
| distractor | 68 | 58 | 0 | 708 / 2156 | 512 / 1024 |

The two early marks were inside "stop dictating" (744 ms before the end, after "stop") and "stop it" (284 ms): neither
is a phrase the rule may close (a stop, and dictation's own command), and words decoded after a mark undo it, so
neither cut anything in the integrated run. For commands the model marks the end later than the early close it
replaces, so it mostly helps task requests and commands that take your words. `say` voices have clean phrase-final
prosody and no hesitations: real voices will be marked later and sometimes early, which is why the merge holds stay.
