# As-built: Use the kept screen read for show numbers and name lookups in command mode

**Shipped:** in PR #208
**Ticket:** NH-204
**Spec:** [2026-12-14-nh-204-kept-read-commands-design.md](../specs/2026-12-14-nh-204-kept-read-commands-design.md)

## Differs from the spec

- The spec lets the follower move the subscription whenever an app comes to the front in command mode. As shipped it holds off while a task runs (`ScreenWatching.holdFollowing`, called by `ActionExecutor.watchingForTakeover` around every task), so a step's settle is always judged on the app it acted in, as in NH-200. An activation during a task is followed when the task ends (the follower waits, checking every 250 ms), if the follower is still on.
- `KeptRead.mayServe` also refuses the kept read when the user's own key press, click or scroll (the hardware idle clocks the takeover watch already reads) came after the walk began: apps do not reliably notify a scroll or a key press.
- Moving the subscription off an app stops removing its notices after the first one that times out (`.cannotComplete`), so leaving a hung app costs one 0.25 s timeout instead of one per notice.
- `openPicked` (a spoken pick from a file list, which acts outside `execute`) drops the kept read too.
- Testing: there is no separate table for `KeptRead.mustReadAgain`; the executor test that an unconfirmed kept click reads again covers that rule.
