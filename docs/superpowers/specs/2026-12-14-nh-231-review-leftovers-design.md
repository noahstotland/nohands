# NH-231: Fix the flaky pipeline test and the small faults the last reviews left open

**Date:** 2026-12-14
**Status:** Shipped
**Ticket:** [NH-231](https://github.com/noahstotland/nohands/issues/231)
**Shipped:** in PR #232, as specified

## Goal

One pipeline test fails about one full-suite run in five under load, and the reviews of NH-218, NH-220, NH-222 and NH-227 (PRs #224, #223, #225, #229) left small faults open. This ticket fixes each one with the smallest change and a test that fails for the real bug. It adds no features.

## What gets built

### 1. The flaky test waits on its event, not on a sleep

`abandonedSpeechClearsItsRowAfterAQueuedPartialAndADroppedUtteranceReleasesAWaitingMerge` (`Tests/NoHandsMacTests/ASRLoopTests.swift`) holds words in a `MergeBuffer`, tells it the closed utterance was dropped, sleeps 150 ms and then reads what was released. The sleep stands in for the merge buffer's 20 ms window timer firing and the buffer emitting the held words. On a loaded Mac the timer task can start late, so 150 ms is sometimes not enough.

The `drive` helper in the same file has the same pattern (`settleMs`, 150 or 400 ms, after `runASR` returns), for words the merge window holds.

New private helper in the test file, `released(_ merge: MergeBuffer, within:)`: polls `merge.isHolding` (an existing read-only property) until the buffer holds nothing, failing the test with `Issue.record` when it still holds words after the limit (5 s, well under the 20 s safety timeout the test tells apart). Once `runASR` has returned and nothing is held, nothing can be emitted any more (an emit only ever comes from a held `pending`), so the stream is finished and read in full: a stray extra emission still fails the test, as it did with the sleep. Both the flaky test and `drive` use it; `settleMs` goes away.

`MergeBuffer` itself does not change (NH-228 owns its merge window).

### 2. A near-miss stop is judged by whether NoHands was busy when it was spoken

Today `handle(transcript:trace:)` reads `isBusy` when the consumer reaches the utterance, and again in `process` after the speaker check. An utterance waits in the job queue behind the one before it (which may be on its speaker check, NH-220), and on its own speaker check. If the task ends in that time, a near miss of a stop phrase ("Aboard.") heard during the task is routed as a new request.

`VoicePipeline` (`Sources/NoHandsMac/VoicePipeline.swift`):

- `Job` gets `busy: Bool` (default false): NoHands was busy (a task ran, or it spoke) when the utterance closed.
- The merge buffer's `emit` closure in `start()` already reads `busyFlag` to decide whether the words are a stop; it now reads it once and puts that value in the `Job` it queues.
- The consumer passes it on: `handle(transcript:trace:busy:)`, a new parameter with default `false`, so every existing caller keeps compiling. `handle` takes `busy || isBusy` once on entry and uses that one value for the own-voice echo check (`ownVoiceHeard`), the speaker check's class (`voiceGateDrops`) and the `Job` it builds.
- `process` reads `job.busy || isBusy` instead of `isBusy` for its near-miss check. A near miss spoken while busy whose task has ended by then is dropped there (row cleared, log line `stop (near miss)`), never run.

### 3. A test for the near-miss stop while NoHands speaks

`aNearMissStopStopsARunningTaskAndIsNoStopWhenIdle` (`Tests/NoHandsMacTests/VoicePipelineTests.swift`) becomes `aNearMissStopIsAStopOnlyWhenSpokenWhileATaskRunsOrNoHandsSpeaks`, one table over four states: a task runs, NoHands speaks with no task, the words were spoken during a task that ended before they were handled (a task runs and ends, then `handle(…, busy: true)`), nothing runs. Only the idle row runs "Aboard." as a request.

### 4. One stop shows one `stopping` row

When the merge window releases a stop while a task runs, it is queued for the consumer and also handed to `stopReleased` at once (NH-227). The review of #229 found that one stop can show two `stopping` rows, naming the order in which the consumer takes the stop's listening row and waits on its speaker check while `stopReleased` opens a row of its own.

Traced on `main`, that order does not happen: `stopReleased` acts only while a task runs, and while a task runs `handle` classes stop words as a stop, whose speaker check returns without waiting, so the consumer marks the row `stopping` in `busy(_:)` first and the stop lane then sees `handledStop` and does nothing. §2 keeps it so (`handle` now classes by the value the merge buffer used).

The two rows do happen through the partial fast path. A stable stop partial ("abort") stops the task and marks its row `stopping`; the stop utterance's final words then arrive and are absorbed only if they are an exact stop phrase (`attention.isStop(text)`). A final pass that hears a near miss ("Aboard.") is not absorbed: while the task unwinds it goes to `busy(_:)`, which takes near misses as stops and marks a second row `stopping`; once the task has ended it runs as a new request.

`handle`: the fast-stop absorb check reads `attention.isStop(text, busy: true)`. A task was running when the partial stopped it, so a near miss of a stop phrase is that same stop. It also sets `handledStop` to the words' `speechEnd`, so when the merge window handed the same words to the stop lane and the consumer got there first, `stopReleased` does nothing (it would otherwise open a second `stopping` row once the fast-stop window had been cleared). Test: `stopPartialCancelsATaskWithoutAQueuedUtterance` becomes a table over the final words ("stop", "Aboard.") and whether they arrive before or after the task unwinds (the early ones also handed to `stopReleased`); each shows one `stopping` row and makes no new request.

### 5. The model's `window` action follows the window-button rule

A model step's `window` action with `minimize` or `maximize` does what pressing the minimize or zoom button does, which NH-217 and NH-222 refuse unless the request asks for it. The action was not checked.

`PointClickGuard.windowActionBlocked(_ actions: [Action], goal: String) -> String?` (`Sources/NoHandsCore/PointClickGuard.swift`): `minimize` needs the minimize words (`allows(.minimize, goal:)`: minimize, hide), `maximize` the zoom words (`allows(.zoom, goal:)`: zoom, maximize, full screen); `restore` and `focus` are always allowed. The failure is `blocked: window minimize not allowed for this request` (or `maximize`). A negated word ("don't minimize it") allows nothing, as for the buttons. Call site: `TaskRunner.act`, chained with `ShortcutGuard.blocked`, `TabGuard.blocked` and `MenuBarGuard.blocked` (a one-line additive edit; `act` serves both task loops and route replay). Grammar commands and pack phrases are not model steps and are unchanged.

`docs/tasks.md`: the point-click paragraph and the actions list say a `window` minimize or maximize step needs the same words.

### 6. The speech-bench usage line lists every flag

`Sources/nohands-cli/main.swift` usage: `speech-bench` gets `[--scoring on|off|shadow] [--margins <t>,<r>] [--scores <file>]` and one line saying what they do, matching `docs/cli.md` (`--enroll` is already listed).

### 7. The own-voice sample is retried; the voice print file is read bounded

- `VoiceGate.warmOwnVoice` (`Sources/NoHandsMac/VoiceGate.swift`): an attempt that ends with no print clears itself (when it is still the current attempt, by a counter), so the next line NoHands says starts a new one. Today a failed attempt stays in `ownPrint` until a speaker check happens to run while NoHands talks. `ownVoice` no longer clears it (that could clear a newer attempt).
- `VoicePrintStore.load` reads at most `VoicePrint.maxBytes + 1` bytes (`ConfigFile.readRegularFile(_:limit:)`, as `PackStore` does). `VoicePrint.maxBytes` (64 KiB, `Sources/NoHandsCore/VoicePrint.swift`) names the limit `decode` already applies, so a larger file is still rejected, now without reading it whole.

## Calls I made

- **Poll `isHolding` rather than add a hook to `MergeBuffer`.** NH-228 owns the merge window; `isHolding` is an existing read and is exactly the state the sleep stood in for. The poll has a 5 s limit so a regression fails rather than hangs.
- **Busy at close is the merge buffer's `busyFlag` at emit**, the same value it already uses to decide a stop, OR'd with `isBusy` when `handle` starts. A task that starts or speech that begins later still counts, as before; one that ends later no longer un-busies the utterance.
- **The two-row order the #229 review named is not changed in code**: it cannot happen on `main` (traced in §4); the fast-stop path that does show two rows is fixed instead.
- **A late near-miss stop is dropped silently** (its row cleared, as the existing near-miss-while-speaking branch does), not shown as `stopping`: there is nothing left to stop.
- **`window` restore and focus are not guarded.** Restore undoes a minimize or zoom; focus brings a window forward, as `open_app` does.
- **The rule sits at the task's guard site, not in `ShortcutGuard.blocked`**, which also judges grammar near misses, pack phrases and the speaker class; those do not carry model `window` actions and should not change here.
- **No test for the bounded voice print read.** A file over 64 KiB was rejected before and is rejected now; only the memory read differs, which a unit test cannot see without a huge file.
- **20 runs under load** are proved with `scripts/test.sh` in a loop while a `swift build` of a scratch copy of the repo runs beside it.

## Testing

- `ASRLoopTests`: every test in the file runs without wall-clock sleeps (the flaky one included).
- `VoicePipelineTests.aNearMissStopIsAStopOnlyWhenSpokenWhileATaskRunsOrNoHandsSpeaks` (was `aNearMissStopStopsARunningTaskAndIsNoStopWhenIdle`): table over running, speaking, ended-while-queued and idle. Fails without §2 (the ended row makes a third model request).
- `VoicePipelineTests.stopPartialCancelsATaskWithoutAQueuedUtterance`: the final words "stop" and "Aboard.", before and after the task unwinds, show one `stopping` row and make no request. Fails without §4 (two rows; a third model request).
- `PointClickGuardTests`: one table for the `window` action rule (minimize, maximize, restore, focus; with, without and with negated words).
- `VoiceGateTests`: a failed own-voice attempt is retried by the next `warmOwnVoice`. Fails without §7 (one attempt only).
- Full suite: `scripts/test.sh` 20 times in a row while another build runs.
