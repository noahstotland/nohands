# As-built: Make the task loop remember its actions, verify done and survive errors

**Shipped:** in PR #199
**Ticket:** NH-194
**Spec:** [2026-12-14-nh-194-task-loop-repair-design.md](../specs/2026-12-14-nh-194-task-loop-repair-design.md)

## Differs from the spec

- The spec says a retry never starts if it could end past 2.5 × the call deadline. `RetryPolicy.delay` counts one call per attempt, but `ClaudeIntentResolver.resolve` asks again once with `max_tokens` 4096 inside that attempt when a reply is cut off. So one step can make up to 6 calls (3 attempts × 2) and run to about 3.5 × the deadline.
- A step that said `done` with actions reads `ok, said done` in History (`(ok, said done, screen changed)`). The spec lists only `ok` and `FAILED: …`.
- History quotes a URL's host like other names: `open_url "youtube.com"`, not `open_url youtube.com`.
