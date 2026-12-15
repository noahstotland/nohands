# NH-204: Use the kept screen read for show numbers and name lookups in command mode

**Date:** 2026-12-14
**Status:** Shipped
**Ticket:** [NH-204](https://github.com/noahstotland/nohands/issues/204)
**Shipped:** in PR #208, with differences: [as-built](../as-built/2026-12-14-nh-204-kept-read-commands.md)

## Goal

NH-200 added `ScreenWatcher`, which hears the frontmost app's Accessibility notifications, and a kept walk in
`ScreenObserver` that the task loop may serve again while nothing was notified. Spoken commands get none of it:
`show numbers` (`ActionExecutor`, `case .showLabels`) and `click <name>` walk the whole tree through
`ElementProviding` every time, and the watcher only follows an app while a task step settles.

This ticket keeps the watcher on the frontmost app in command mode and lets `show numbers` and `click <name>` answer
from the last read when nothing can have changed since, walking again otherwise. A wrong click is worse than a slow one:
on any doubt the executor reads again, and the click recheck from NH-195 stays in force for every click.

## What gets built

### Core (pure, table-tested): `Sources/NoHandsCore/KeptRead.swift` (new)

`enum KeptRead`, the rules for when a spoken command's kept read may be used. It reuses NH-200's
`NoticeLog.mayReuse` and adds only stricter conditions:

- `stamp(_ log: NoticeLog, frontmost: Int32?, nowMs: Int) -> KeptStamp?`: the stamp for a walk about to start. Only
  when the log follows the app in front and its subscription is in place (`isListening`); otherwise nil and the walk
  is not kept. A walk taken before the subscription existed could have missed a notice, so it never serves.
- `mayServe(_ stamp: KeptStamp?, log:, frontmost:, nowMs:, sameScreens: Bool) -> Bool`: a stamp exists, the walk was
  for the same screens, and `NoticeLog.mayReuse` holds (same app followed and in front, nothing notified since, an app
  that notifies, at most `NoticeLog.keptMaxAgeMs` = 5000 ms old). Nothing is loosened.
- `stands(after action: Action) -> Bool`: whether the kept read survives an action the executor ran. Only actions that
  touch nothing but NoHands's own overlay or state: `showLabels`, `hideOverlay`, `showGrid`, `zoomGrid`, `setMode`,
  `setSpokenFeedback`. Every other action (a click, a key press, a scroll, typing, opening an app, a pointer move that
  can reveal hover controls, a media key) drops it, whether it succeeded or failed: apps do not reliably notify a
  scroll, and a press may change the screen after the notice window.
- `mustReadAgain(_ choice: ClickChoice?) -> Bool`: a click whose element came from a kept read is taken only when the
  NH-195 recheck confirmed the element live (`ClickCheck.choose` gave `.click` or `.press`). No element (the name is
  not in the kept read), no recheck (the walker can no longer tell the element apart) or a failed recheck (gone,
  covered) means read again and resolve the name on the fresh read.

### Mac: the kept read in `ActionExecutor`

- New init parameter `watcher: (any ScreenWatching)? = nil`. Nil (the CLI, the scenario runner, tests that do not pass
  one) keeps today's behavior exactly: every lookup walks.
- New stored state `keptRead`: the elements, stamp and screens of the executor's last walk of its own `ax`. It is the
  same walker that `show numbers` and `click <name>` use today, so a read contains exactly what it did (the task loop's
  walker has a larger budget and is not used), and the element ids in a kept read are the ids `ax` handed out on its
  last walk, which `AXQuery.recheck` needs.
- `freshElements()` (the walk `show numbers` and `click <name>` already use, with its Chromium exposure re-walk) now
  drops the kept read, stamps with `KeptRead.stamp` before walking, and keeps the walk it returns when the app in front
  is still the stamped one afterwards. A cancelled exposure wait keeps nothing.
- New `lookupElements() -> (elements, kept: Bool)` in `Sources/NoHandsMac/ActionExecutor+KeptRead.swift`: the kept
  read when `KeptRead.mayServe` holds, else `freshElements()`. It logs `lookup: kept read (<n> elements)` (a count, no
  titles).
- `case .showLabels` uses `lookupElements()`.
- `case .click` with `.element(name)` uses `lookupElements()`. The click then resolves as before; when the elements
  came from the kept read and `KeptRead.mustReadAgain` says so, it walks again with `freshElements()` and resolves
  and rechecks on that read. The recheck that decides the click is always the one on the read the click resolved on.
  `click <number>` with badges up resolves from the badges as before (they came from the walk that showed them) and
  is rechecked through `ax` as before.
- `execute` drops the kept read after every action for which `KeptRead.stands(after:)` is false, before returning a
  failure too. `releaseHeldButton()` and `releaseAll()` drop it (a released button can finish a drag or a click).
- Every walk of `ax` keeps the invariant "the kept read is `ax`'s last walk": the harness path's name lookup
  (`resolve(.named)` in `ActionExecutor+Harness.swift`) drops it before it walks, and other walks of `ax` happen only
  inside actions that drop it.
- `move to <name>` and the harness path's named element actions (`set`, `type into`, `clear`, `select`, `check`) keep
  walking every time: their native fallback clicks without the NH-195 recheck, so an older read is not worth the risk.

### Mac: following the frontmost app in command mode, `ScreenWatcher.swift`

- New `@MainActor public func followInBackground()` on `ScreenWatcher`: points the subscription at the frontmost app as
  `followFrontmost()` does (NoHands's own pid is never subscribed; moving to another app first removes the previous
  app's notifications and run-loop source, so the app that lost focus is unsubscribed), with the same required
  notices and the 0.25 s messaging timeout NH-200 added.
- `followFrontmost()` keeps its contract for the task loop: true when the subscription was started since the last
  time the task loop asked. A subscription the background follower started counts, so a task step that switched apps
  still polls exactly as in NH-200 (its first notices were sent before the subscription existed). This is how the
  follower leaves task settling unchanged.
- New `@MainActor public final class FrontmostFollower`: observes `NSWorkspace.didActivateApplicationNotification`
  while `isEnabled`, and on each activation schedules one `followInBackground()` 100 ms later on the main actor,
  replacing a pending one, so a burst of activations costs one subscription and none runs inside the activation
  callback. Turning it on follows the frontmost app at once (scheduled the same way); turning it off cancels the
  pending follow and stops observing. It does not unsubscribe: the standing subscription is NH-200's.

### Wiring: `Sources/NoHands/AppDelegate.swift`

- The pipeline's `ActionExecutor` gets `watcher: ScreenWatcher.shared`.
- One `FrontmostFollower(watcher: ScreenWatcher.shared)`, enabled while the pipeline is running, not paused and in
  command mode (`refresh()` keeps it in step with `mode`, `userPaused` and `axPaused`), off otherwise.

### Docs

`docs/voice-commands.md`: the note about `show numbers` and `click <name>` timing says that saying one again while
the app sent no change answers at once from the last read. The architecture spec's paragraph is untouched (it does
not describe how a lookup reads).

## Security

The follower is not an input hook: it observes app activations through `NSWorkspace` (no event tap) and moves the
existing NH-200 subscription, which records only a notice's kind, pid and time for the frontmost app. No new action
type, no network access, and nothing new is logged beyond an element count. The kept read holds exactly what a fresh
walk returned, lives only in memory, is served for at most 5 s, and is dropped by any action that could change the
screen. Every click still goes through the NH-195 recheck and the press guard; a click from a kept read that is not
confirmed live reads again before acting.

## Calls I made

- **The executor keeps its own read instead of asking `ScreenObserver`.** The observer walks the task loop's
  `AXQuery`, which has a larger budget than the executor's: serving `show numbers` from it would change what the read
  contains (out of scope), and its element ids belong to another walker, so the click recheck through `ax` could not
  confirm them. The rules come from the same `NoticeLog.mayReuse`; `ScreenObserver` is unchanged.
- **A stamp requires a subscription already in place.** NH-200 stamps whenever the followed app is in front; for
  command mode, where the follower subscribes a moment after an activation, a walk made in that gap could miss a
  notice, so it is never kept. Stricter, not looser.
- **Only overlay and state actions leave the kept read standing.** Notably a scroll, a key press, a pointer move and
  a click all drop it, even when the app notifies them, because NH-200 found scrolls and key presses are not reliably
  notified.
- **A kept read that does not confirm reads again**, rather than clicking at the kept point unchecked: when the name is
  missing from the kept read (the kept walk may have been cut short by its budget), when the walker cannot recheck the
  element, and when the recheck says it is gone or covered.
- **`move to <name>` and the harness path's named actions keep walking.** Their fallbacks click or move without a
  recheck.
- **The follower runs only in command mode and while the pipeline listens.** Dictation and sleep do not use lookups.
  Leaving command mode does not unsubscribe; NH-200 already keeps a standing subscription after a task.
- **100 ms coalescing delay** for activations, not a config key.
- **`followFrontmost()` reports a background subscription once.** This keeps NH-200's "an app switch during a step
  polls" without touching `TaskRunner` (another ticket's file). Between tasks it can make the first settle after an
  app switch poll where NH-200 would not have (switching A to B and back to A); that is more conservative, never
  less.

## Testing

- `Tests/NoHandsCoreTests/KeptReadTests.swift`: one table for `stamp` and `mayServe` (fresh and quiet serves; a
  notice, another app in front, another app followed, a walk stamped before the subscription, other screens, too old,
  an app never heard from, no stamp do not), one table for `stands(after:)`, one table for `mustReadAgain`.
- `Tests/NoHandsMacTests/ActionExecutorTests.swift`, with `FakeWatcher` (from NH-200) and `FakeElements`: one table
  that `show numbers` and `click <name>` use the kept read when nothing was notified and walk again after a notice, an
  app switch, an action that does not leave it standing, and with no watcher; one test that a kept read whose recheck
  is not confirmed walks again before clicking, and the click lands on the fresh read.
- `scripts/test.sh` and `swift build --disable-keychain` clean.
- Manual checks, not run on this machine (no Accessibility for the agent's process, and the owner may be using the
  Mac): timing of `show numbers` said twice in Safari or Chrome and in a native app (Finder, Notes), before and after;
  `click <name>` right after `show numbers` answers without a second walk; after scrolling by hand or by voice the next
  `show numbers` walks again; a task that switches apps still polls on that step.
