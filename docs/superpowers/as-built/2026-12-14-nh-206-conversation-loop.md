# As-built: Run a task as one conversation with tools, screenshots and streaming

**Shipped:** in PR #209
**Ticket:** NH-206
**Spec:** [2026-12-14-nh-206-conversation-loop-design.md](../specs/2026-12-14-nh-206-conversation-loop-design.md)

## Differs from the spec

- **Server-side fallback.** The request sends `fallbacks: "default"`, so the API can decline part of a reply and let another model go on, marking the point with a `fallback` content block. The spec's stream events were `.call`, `.end` and `.failed`. There is now also `.switched`, sent when a `fallback` block starts, and `TurnEnd.voided`.
  - A call cut short at the boundary never runs.
  - Held acts from the declined part (in a confirm turn) are answered `not run: the reply switched models`.
  - A `done`, question or stop from the declined part no longer decides the turn.
  - Calls that already ran before the boundary are not echoed back, as the API requires. The next turn reports them as text, sanitized like a result. Thinking and tool-use blocks before the last `fallback` block are left out of the echo, and the `fallback` block stays where it was.
- **Line splitting.** The stream is split into lines at LF only, dropping a CR before it (`EventLines`). Foundation's `bytes.lines` would also split at U+2028, U+2029 and U+0085, which could cut a tool input in two.
- **Password fields.** The native walk keeps only an element's role, so a password field (role `AXTextField`, subrole `AXSecureTextField`) was invisible to the picture check. `ElementRules.states` now adds a `secure` state for such fields, and `ConversationPicture.withheld` checks it. The model is not shown this state.
- **Point clicks.** The conversation loop always requires a picture for a point click. A point is refused when the turn has no picture: with `taskScreenshots` off, when the picture was withheld, or when the API refused it. The spec said only that a point is valid in the turn's first call.
- **Empty replies.** A reply with no content is not committed, since the API refuses an empty assistant turn. The same turn goes again with the nudge, and it counts as a bad reply. Empty text blocks are dropped from the echoed content.
- **Errors.** `.failed` carries the HTTP status an `error` event stands for: 413 for `request_too_large`, 401, 403, 404, and 500 for an unknown kind. So only a real malformed request counts toward the two rejections.
- **Confirm turn.**
  - A confirm turn whose acts differ from the claim runs them as an ordinary step. The `done` after them no longer stops them.
  - Past the step cap, anything but a confirmation ends `stuck` before anything runs or is asked.
  - A bad reply in the confirm turn keeps the claim for the next turn.
