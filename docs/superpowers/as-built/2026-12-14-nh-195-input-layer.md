# As-built: NH-195 input layer follows the keyboard layout, the focus and the user

**Shipped:** in PR #197
**Ticket:** NH-195
**Spec:** [2026-12-14-nh-195-input-layer-design.md](../specs/2026-12-14-nh-195-input-layer-design.md)

## Differs from the spec

- The spec says a scroll moves the pointer into the focused window when it is outside it. As built, the pointer is not moved while NoHands holds a mouse button (`hold click`, a drag), because that move would drag; the scroll then goes where the pointer is, as before. `InputSynthesizing` gained `isHoldingButton()` for this.
- The spec's `UserTakeover.detect(_:own:start:)` takes a `TakeoverStart` (the watch's start time and pointer), not two separate values.
