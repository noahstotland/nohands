# As-built: Settle the screen from Accessibility notifications instead of polling

**Shipped:** in PR #201
**Ticket:** NH-200
**Spec:** [2026-12-14-nh-200-notification-settle-design.md](../specs/2026-12-14-nh-200-notification-settle-design.md)

## Differs from the spec

- The spec measures quiet from the newest notice. As shipped it counts from the newest notice or the start of the wait, whichever is later (`max(newest, startMs) + quietMs`): the last action's own notices may not have arrived when it returns, so a step is never read the instant it ends.
- `ScreenNotice` also subscribes to selected rows, cells and columns changed (tables and lists often send only these when the selection moves), main window changed, and window minimized and restored.
- The spec allows the kept read after any step but a scroll, find or drag. As shipped, no key press gets it either (`NoticeSettle.mayReuse(after:)`): Page Down, Space, arrows, Home and End scroll without a reliable notice.
- A `oneLook` step waits at most `minSettleMs + settleQuietMs` (450 ms by default) for quiet, not the whole `settleMs`, so an app that keeps notifying (a playing video's clock) does not slow small edits.
- The spec's `followFrontmost()` returns true when it moved to another app. As shipped it returns true whenever the subscription was started just now, for another app or as a retry, and the step then polls. A subscription counts only when value changed, focused element changed and element destroyed register (`NoticeLog.listening()`, `isListening`); they are registered first, with a 0.25 s messaging timeout, so an app that does not answer costs a few short waits; one that failed is retried at the next settle. An app heard from before whose subscription is not in place is not treated as one that notifies, so its silence never means "nothing changed".
- With `settleMs` 0, only a `none` step may get the kept read; other steps always walk.
- A walk is not kept under the followed app's pid when the app in front changed during the walk (checked before and after).
- The deferred scope (command mode, `show numbers` and name lookups) is ticket [NH-204](https://github.com/noahstotland/nohands/issues/204).
