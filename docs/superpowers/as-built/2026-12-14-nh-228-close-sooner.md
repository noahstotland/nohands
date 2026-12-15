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
- **The added pass runs only within `silenceMs − 500` of the short pause** (or, with no pause pass, of the last
  partial that heard new voice; partials that come on through the quiet, as in a noisy room where the pause tracker
  is not usable, do not restart the count). With the default 1000 ms that is about 300 ms before the full close. On
  the first try one "scroll up five" was marked 1032 ms after the speech, just before the full close, decoded over a
  different window as "Scroll at five" and went to the model. Later than that the pass saves little and decodes the
  speech a second time. A first version counted from the latest partial, so in noisy audio the pass could land after
  a full second (code review pass 1); the count above cost 2 slow commands and about 100 ms at the task-request
  median on the bench, against 0 changed verdicts.
- **The model hears at most the first 4 seconds of an utterance** (the early limit: no pause or early pass closes
  after that), each utterance starts from a reset, a cancelled call does not turn the model off (only a model error
  does, until relaunch), and a piece that only asks for a partial queues it before the model hears the piece, so the model's time never
  delays a partial. Its time on the audio loop, from the bench (`model time on the audio loop`): p50 7 ms, p95 9 ms,
  max 15 ms per 64 ms piece; p50 28 ms, max 126 ms for an utterance's first call (its audio so far).
- **Voice heard again keeps an optional continuation waiting** (code review pass 3). The spec relied on the VAD's
  speech start, which an open segment never reports again, and the first version on a partial's words, which come a
  VAD chunk, a partial interval and a decode after the voice. `SpeechFrontEnd` (`PartialTranscripts.swift`, NH-227's
  file; a small additive edit) now tells `MergeBuffer.voiceHeard(_:)` whenever its pause tracker goes between voice
  and quiet (code review passes 3 and 4): voice after a command is held, or voice already on when its early pass is
  accepted, keeps it waiting for the words, and a partial still does the same. With `partialTranscripts` off nothing hears voice resume, so
  `EndpointPolicy.optionalContinuations` is off there and those commands wait the full silence, as before.
- **The end-of-utterance rule also refuses words the guards hold** (security review pass 1). The spec excluded
  destructive and asking-first commands; as first built, `click send` (a named-element click) and requests such as
  "send bob a message …" or "quit slack" (the guards allow a verb the goal names) could close on the model. Now
  `closesOnEndOfTurn` refuses any phrase that names a hard word, a guarded verb or any word form that lets a task step
  past a guard ("order", "deleted", "exit", "shut"; security review pass 2), parsed or not, anything the speaker check
  guards (a Return, a send chord, emptying the Trash), a macro with such a step, and a spoken yes ("yes", "do it":
  it may be the answer that lets a held send go ahead; security review pass 3). On the bench "delete the
  old files" and "send a message to the team saying I'm running late" went back to the full wait (one more slow
  command, 46 → 47). The merge buffer also refuses the end-of-utterance close while busy (a task runs, or NoHands
  is speaking or spoke under a second ago): a task or a held phrase may be waiting for these words as its answer
  (security review pass 4). Busy is a wider test than "an answer is awaited", but it is the flag the merge buffer
  already holds, and a task's other speech (steering, a stop) loses nothing it needs. The bench never sets busy.
- **The audio loop waits at most 300 ms for the model** (`BoundedDetector`, security review passes 1 and 2, code
  review pass 6): a later answer, or waits that run more than 300 ms past the audio fed (a model slower than real
  time), count as "not ended" and that utterance waits by silence, so a stuck or slow model never holds up partials or
  the stop check. There is one per loaded model, in the app and in the bench, so a late call from a stopped session
  never interleaves with the next one's.
- **The added pass needs a pause or early pass from the utterance's last ending,** and only in command mode. A
  partial that hears new voice after a pause pass clears it (code review pass 2: "make it … bigger" could otherwise
  add a pass before the final short pause), and outside command mode the merge buffer would reject the pass anyway,
  so it is not decoded.
- **The bench credited a held command's release to a rejected added pass.** A destructive command's words act at the
  full close with no new decode, so the replay took the end-of-utterance pass before it as the close ("lock screen"
  at 768 ms on one run). The app rejected that pass (destructive never closes on the model); the replay now treats
  any pass whose words are held for safety as not taken.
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
noise), then `nohands-cli speech-bench` (fast mode) with the default config on the same corpus: `main` at a21d4f7, this
branch at 4ebe42f with `--end-of-turn off` (the silence rule only) and `--end-of-turn on` (the shipped default),
and the head after the reviews. `main` has since gained NH-219 (acoustic scoring, off by default) and NH-231; merged
in, they changed no file's result on this branch (the runs just before and after the merge, at bd9e16b and ef72bc0,
agree on every file's verdict and within 100 ms on every file's time to action), so `main`'s numbers are from
a21d4f7. Other agents' builds ran on this Mac during the runs, so wall-clock parts
(recognizer, hold) are noisy; the endpoint is audio time. `main`'s bench prints neither count: its slow commands are
counted from its JSON (`endpointMs` ≥ 1000 on correct commands); it has no cut-off rule, so its cut-offs are not
known.

| Build | Files | Accuracy | False accepts | Correct commands waiting ≥ 1000 ms | Cut-offs | Endpoint p50 | To action p50 | To action p95 |
|---|---|---|---|---|---|---|---|---|
| main a21d4f7 | 474 | 83.1% | 7/68 | 98/250 | not known | 1148 | 1604 | 1931 |
| branch, model off | 474 | 83.3% | 7/68 | 55/251 | 0 | 1104 | 1251 | 1886 |
| branch, model on (default) | 474 | 83.5% | 6/68 | 44/251 | 0 | 552 | 1028 | 1885 |
| the same after merging NH-227 (68d4566) | 474 | 83.5% | 6/68 | 44/251 | 0 | 552 | 1025 | 1887 |
| after the reviews, merged with NH-219 and NH-231 (aaba067) | 474 | 83.5% | 6/68 | 47/251 | 0 | 552 | 1026 | 1889 |

Commands and task requests, ms from the end of speech to action:

| Set | main p50 / p95 | model off p50 / p95 | model on p50 / p95 | after reviews p50 / p95 |
|---|---|---|---|---|
| commands (318 files) | 1140 / 1964 | 586 / 1875 | 594 / 1872 | 581 / 1873 |
| task requests (40 files) | 1765 / 1907 | 1773 / 1904 | 1568 / 1892 | 1666 / 1894 |

By family (correct commands waiting ≥ 1000 ms / correct; to-action p50):

| Family | main | model off | after reviews (model on) |
|---|---|---|---|
| per app | 25/25, 1758 | 4/25, 507 | 3/25, 502 |
| volume | 6/9, 1261 | 0/9, 1100 | 0/9, 1020 |
| site and search | 8/8, 1247 | 7/8, 1168 | 5/8, 1158 |
| click and numbers | 10/20, 601 | 6/21, 973 | 5/21, 967 |
| overlay | 3/11, 536 | 0/11, 538 | 0/11, 526 |
| media | 4/16, 528 | 2/16, 525 | 2/16, 489 |
| rewrite | 3/3, 1699 | 3/3, 1694 | 2/3, 1693 |
| text edit | 6/19, 459 | 6/19, 454 | 6/19, 453 |

- **Pack phrases:** 21 of the 25 now close at the early close (about 1270 ms sooner each: no full silence, no merge
  hold); the four left are early passes that heard something else.
- **Optional continuations** stop listening at the early close and then wait the 600 ms hold: "zoom in", "do not
  disturb on" and "spoken feedback on" act about 1.7 s sooner (they used to wait the unfinished window), "right click",
  "double click", "hide" and "find" about 770 ms sooner, volume and media about 165 ms sooner. "Click and numbers"
  p50 rises because the bare "click" that `main` missed is now correct and counted.
- **No command or task request acted more than 150 ms later than on `main`**, with the model off or on (after code
  review). Before it, two did: "open safari" (+274 ms) and "type see you at five" (+210 ms), closed on the model's
  mark at 956 and 848 ms in noisy audio and then held 600 ms so a continuation could join them, where the silence
  rule acted at about 1250 ms with no hold. The stricter count for the added pass (above) no longer lets a pass land
  that late. Verdicts: one file went from missed to correct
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
