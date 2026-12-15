# NH-200: Settle the screen from Accessibility notifications instead of polling

**Date:** 2026-12-14
**Status:** Shipped
**Ticket:** [NH-200](https://github.com/noahstotland/nohands/issues/200)
**Shipped:** in PR #201, with differences: [as-built](../as-built/2026-12-14-nh-200-notification-settle.md)

## Goal

After a task step acts, `TaskRunner.settle` waits by walking the whole Accessibility tree again every 250 ms until two walks match, for up to `settleMs` (3000 ms). Steps are slower than the app being driven, and a walk can still land on a half-drawn screen. The app never listens to the Accessibility notifications the target app already sends, so it cannot tell "a window opened" or "nothing happened" without re-reading.

This ticket subscribes to the frontmost app's Accessibility notifications, settles when they go quiet, reports "nothing changed" quickly when an action produced none, and keeps the last walk so an unchanged screen is not walked again. Apps that send no notifications keep today's polling.

## What gets built

### Core (pure, table-tested): `Sources/NoHandsCore/NoticeSettle.swift` (new)

- `ScreenNotice`: the Accessibility notifications the watcher subscribes to, raw values being the AX names: window created (`AXWindowCreated`), element destroyed (`AXUIElementDestroyed`, which covers a window closing), element created (`AXCreated`), focused window changed, focused element changed, value changed, title changed, layout changed, sheet created, menu opened, menu closed, window moved, window resized, selected children changed, row count changed, row expanded, row collapsed, and load complete (`AXLoadComplete`, which web content sends). Each one describes a change to what a read contains (focus is a state in the read since NH-193), so every kind invalidates the kept read.
- `NoticeLog`: what the watcher has heard this session, as plain values (times in ms on the watcher's clock).
  - `pid` (the app it follows), `generation` (bumped by every notice from that app and by every change of app), and the notice times from that app (the newest 64).
  - `follow(_ pid:)`: a new pid bumps the generation and clears the times; the same pid changes nothing.
  - `record(_ notice:, pid:, atMs:)`: a notice from the followed app bumps the generation, appends the time and marks the app as one that sends notices; a notice from any other pid (a late one from the app just left) is ignored.
  - `notifies(_ pid:)`: whether that app has sent at least one notice this session.
  - `times(since:)`: notice times at or after a moment.
  - `mayReuse(_ stamp: KeptStamp, frontmost:, nowMs:)`: the kept read may be served only when the frontmost pid, the followed pid and the stamp's pid are the same, the generation is unchanged since the stamp, the app is one that notifies (an app that never sends notices never bumps the generation, so its kept read would never go stale), and the stamp is at most `keptMaxAgeMs` (5000 ms) old.
- `KeptStamp`: pid, generation and time of a walk.
- `SettleVerdict`: `wait(untilMs:)`, `readNow`, `nothingChanged`, `poll`.
- `NoticeSettle(quietMs:, graceMs:, limitMs:)` with `verdict(startMs:, notices:, nowMs:, appNotifies:)`:
  - No notice yet and the app has never sent one: `poll` (today's polling).
  - Past `startMs + limitMs`: `readNow` when there were notices, `nothingChanged` when there were none.
  - No notice yet: `nothingChanged` once `graceMs` (capped at the limit) has passed, else `wait` until then.
  - Notices: `readNow` once `quietMs` has passed since the newest, else `wait` until that moment, capped at the limit.
  - `defaultGraceMs` = 300.
- `NoticeSettle.mayReuse(after actions:)`: false after a scroll (`scroll`, `scrollIn`, `scrollTo`), a find on the page (`findOnPage`, which scrolls) or a drag. Scrolling moves every frame in the read, and apps do not reliably send a notice for it, so a "nothing changed" verdict after these always walks again.

### Core: `AppConfig.settleQuietMs`

New key, default `150`, clamped to 0 to 2000. How long the notifications must stay quiet before the screen is read. `0` turns notification settling off: every step polls as before.

### Mac: `Sources/NoHandsMac/ScreenWatcher.swift` (new)

- `ScreenWatching` protocol (`Sendable`): `@MainActor followFrontmost() -> Bool` (point the subscription at the frontmost app; true when that moved it to a different app), `log() -> NoticeLog`, `nowMs() -> Int`, `frontmostPID() -> Int32?`.
- `ScreenWatcher: ScreenWatching`, one per process (`ScreenWatcher.shared`, a `static let`, so the callback's context pointer can never outlive it). Its `NoticeLog` lives in an `OSAllocatedUnfairLock`, so the task loop reads it from any thread; its clock is a `ContinuousClock` origin.
- The subscription is a `@MainActor` class holding the `AXObserver`: `AXObserverCreate` for the pid with a C callback, `AXObserverAddNotification` for each `ScreenNotice` on the app element, and the observer's run-loop source added to the main run loop (the app and the CLI both run an `NSApplication` loop). Moving to another app removes the notifications and the source first. NoHands' own pid is never subscribed.
- The C callback reads the element's pid (`AXUIElementGetPid`, no message to the app) and the notice name, and records them through the lock. Nothing else is read: no element attributes, no values, no text.
- No `@unchecked Sendable`, no `@preconcurrency`: the shared state is in a lock type that is already `Sendable`, and the observer object never leaves the main actor.
- Without Accessibility permission `AXObserverCreate` fails, nothing is heard, and every step polls.

### Mac: the kept read in `ScreenObserver`

- New init parameter `watcher: (any ScreenWatching)? = nil` and a public `watcher` property. Nil (tests, the per-request observer in `ClaudeIntentResolver`) keeps today's behavior exactly.
- The native walk (`observeNative`, no badge overlay) keeps its result: app name, window title, URL, the walked elements and the walk's `complete`, the screens it was walked for, and a `KeptStamp` taken before the walk began (so a notice during the walk makes the result stale, not current).
- `observe(...)` gains `reuse: Bool = false`. Only when `reuse` is true, the screens are the same and `NoticeLog.mayReuse` holds is the kept walk used instead of a new one. Listing, numbering, the cap, media state, browser windows, readings and the found element are still computed fresh from it, so nothing a read contains changes (NH-193). The agent-desktop path is untouched.
- Every fresh native walk replaces the kept one. A kept read is never served across an app switch (pid check on the followed and the frontmost app).

### Mac: `TaskRunner.settle` (only this function and new helpers next to it)

Signature, return type and call sites unchanged; per-step settle time is still measured by the caller, so `settleTimes` and the task benchmark compare as before.

- `policy == .none` or `settleMs == 0`: one observation, now with `reuse: true` (a read-only step such as `look` or `read clipboard` gets the kept read when nothing was notified since).
- `oneLook` and `full` after a step (`actions` given, no `first`), with a watcher and `settleQuietMs > 0`: new helper `settleOnNotices`:
  1. `followFrontmost()`. If that moved to another app (the step switched apps), fall back to polling: the notices of the switch were sent before the subscription existed.
  2. Notices count from the start of the step's action (the running step's `startedAt` in the trail), so notices sent while the action ran count, and notices from before it (a clock ticking while the model thought) do not.
  3. Loop: ask `NoticeSettle.verdict` with the settle start, those notices, the watcher's clock and whether the app notifies. `wait` sleeps (through the injected `sleep`, in slices of at most 250 ms so a stop is noticed); `readNow` observes once with a fresh walk; `nothingChanged` observes once with `reuse: NoticeSettle.mayReuse(after:)`; `poll` falls back to today's loop.
- The first step's Chromium exposure settle (`first` given) and the playback check (`actions` nil) keep polling, and polling never reuses the kept read.

### Wiring (outside this ticket's files, one argument each)

`watcher: ScreenWatcher.shared` on the task loop's `ScreenObserver` in `Sources/NoHands/AppDelegate.swift` (both places it is built), `nohands-cli task` in `Sources/nohands-cli/main.swift`, and the scenario runner (`nohands-cli scenarios`) in `Sources/nohands-cli/Scenarios.swift`.

### Docs

`docs/tasks.md` (how a step settles now) and `docs/configuration.md` (the `settleQuietMs` key).

## Security

The watcher is not an input hook. It subscribes to Accessibility notifications from the one app being driven (the frontmost app at the time the task settles), records only the notice's kind and time, reads no keyboard or mouse events, and reads no element contents from the notice. No new action type, no network access, and nothing is logged. The privacy surface of a read is unchanged: the kept read holds exactly what a fresh walk returned and lives only in memory for at most 5 s of reuse.

## Calls I made

- **Lock-protected log instead of an actor or `AsyncStream`.** The task loop asks "what has been heard" synchronously from the main actor and from the detached walk; an `OSAllocatedUnfairLock<NoticeLog>` gives that without an `await` per question and without weakening concurrency checking.
- **One shared watcher per process.** The AX callback gets a raw context pointer; a process-lifetime `static let` makes it impossible to outlive. There is one frontmost app, so one subscription is enough.
- **The subscription follows the frontmost app when a step settles and stays on it until it moves.** No unsubscribe at task end: the task loop's end is in the loop body, which NH-194 is rewriting. A standing subscription costs one lock and one append per notice.
- **Every subscribed notice invalidates the kept read.** Each one describes a change a read contains; there is no notice in the list that can be safely ignored.
- **Kept read only on request.** Polls and the first observation of a task always walk. Only `settle` asks for reuse (read-only steps and "nothing changed"), so a stale read cannot sneak into the paths that compare reads.
- **Kept read at most 5 s old**, and never after a scroll, find or drag.
- **Grace is fixed at 300 ms**, not a config key: the ticket asks for one new key.
- **An app switch during a step polls.** The new app's first notices were sent before the subscription existed.
- **`show numbers` and name lookups in command mode are not changed.** They walk through `ActionExecutor` and `ElementProviding` directly, which are outside this ticket's files while sibling tickets are in flight. The kept read is used by the task loop only. Follow-up: route `showLabels` and `LabelAssigner.find(named:)` through the observer.
- **The "nothing changed" verdict does not change the outcome the model sees.** It means the read happens after 300 ms instead of a 3 s poll; the step is still recorded as it ran.

## Testing

- `Tests/NoHandsCoreTests/NoticeSettleTests.swift`:
  - one table for `NoticeSettle.verdict`: notification sequences and times in, the verdict out (wait until when, read now, nothing changed, the no-notification fallback to polling, the limit with and without notices, a notice sent while the action ran);
  - one table for the kept read: each `ScreenNotice` kind drops it, an app switch drops it, a different frontmost app drops it, age drops it, an app never heard from never reuses, and a notice from another pid keeps it;
  - one table for `mayReuse(after:)`.
- `Tests/NoHandsCoreTests/AppConfigTests.swift`: `settleQuietMs` added to the existing default and clamp checks.
- `Tests/NoHandsMacTests/ScreenObserverTests.swift`: with a fake watcher, a reuse request with an unchanged generation returns the kept walk without walking; a notice, or a request without reuse, walks again.
- `Tests/NoHandsMacTests/TaskRunnerTests.swift`: with a fake watcher for an app that notifies and no notice, a `full` step settles with one observation after the grace instead of polling; with notices, it waits for quiet.
- Manual checks, not run on this machine (no Accessibility for the agent's process, and the owner may be using the Mac): per-step settle time in three real apps (Safari or Chrome, Finder, a native app such as Notes or TextEdit) before and after, with `nohands-cli task` and `nohands-cli scenarios`; an app that sends no notices still polls.
