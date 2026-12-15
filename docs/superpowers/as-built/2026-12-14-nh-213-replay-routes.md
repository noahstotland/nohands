# As-built: Replay a task done before without the model, checking each step

**Shipped:** in PR #215
**Ticket:** NH-213
**Spec:** [2026-12-14-nh-213-replay-routes-design.md](../specs/2026-12-14-nh-213-replay-routes-design.md)

## Differs from the spec

- **Slot length.** The spec let each slot take one or more words. As built, a compiled route stores `slotWords`: how many words each slot had when the task was recorded. When a request is matched:
  - a spoken value may have at most 2 more words than that;
  - it may not hold a joining word (`and`, `then`, `also`, `after`, `before`, `but`, `plus`, `to`, `saying`, `that`, `with`).

  So "search clipbox for red pandas and play the first one" no longer replays a `search clipbox for {0}` route.
- **Literal words.** A pattern needs at least two words that are not slots (the spec asked for one).
- **Web addresses.**
  - Only query values become slots. The spec also named path segments.
  - The fragment is dropped.
  - A route is not compiled when either of these holds:
    - a query value that is not a slot shares a word of 3 or more letters with the goal;
    - the path holds a slot's word in some other spelling (`/wiki/Red_Pandas`).
  - On load, slot markers are allowed only after the `?`, never in the host or path.
  - A query value becomes a slot only on the site the task started on, a known search site (`SiteSearch.siteNames`), or a host the goal names. On any other host, a query value that holds goal words, even a slot's typed value, means no compiled route. A host is named by its site label only: for `youtube.attacker.com` that is `attacker`. So an address that an injected page talked the model into cannot keep receiving new values.
- **Waits and markers.** A replayed `wait` is capped at 5 s, the decoder's limit (the spec said 10 s). Slot markers use ASCII digits only.
- **Page checks.** A page check is skipped when it already held before the step (only an id in the path changed). The next check that applies is used instead.
- **Slot words in other spellings.** A check whose text still holds a slot's word in another spelling is skipped. A target title like that means no compiled route.
- **Clicks by name.** Only the step's first click by name is compiled, and never onto a menu-bar item, matching `ElementNames.bind`. These mean no compiled route:
  - a later click by name;
  - any harness action naming its element (`.named`).
- **Fixed names.** An app name, menu path, surface item or option that holds a slot's value means no compiled route. The spec had them templated.
- **Joining words when recording.** A task whose typed value holds a joining word (`salt and pepper`) is not compiled, since it could never replay.
- **Clicks by name and the menu bar.** A first click by name that `ElementNames.bind` would leave to the menu bar is not compiled. That happens when the goal allows a menu-bar item with that name.
- **Benchmark.** `routeSteps` is nil on every `task-bench` run, live ones too, since the CLI keeps no routes; it is only set when the app replays.
- **Slot words and filler.** The check for slot words in other spellings ignores filler words such as `the`, and splits at anything that is not a letter or digit, the same way as screen text.
