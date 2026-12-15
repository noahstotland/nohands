# As-built: NH-195 input layer follows the keyboard layout, the focus and the user

**Shipped:** in PR #197
**Ticket:** NH-195
**Spec:** [2026-12-14-nh-195-input-layer-design.md](../specs/2026-12-14-nh-195-input-layer-design.md)

## Differs from the spec

- **Scroll aim.** The spec moves the pointer into the focused window before every scroll. As built, only a task's model step does (the executor's `pressGuard` is set), and never while NoHands holds a mouse button (the move would drag). A spoken `scroll down` scrolls where the pointer is, as before. `InputSynthesizing` gained `isHoldingButton()`.
- **Which walker rechecks a click.** The spec rechecks through `ax`, then `mediaAX`. As built, a click is rechecked only through the walker that issued the element. A step's label goes through the new `labelWalker` init parameter: the task loop's `taskAX`, passed by `AppDelegate`; nil, as in the CLI, leaves label clicks unchecked. While number badges are up the task loop takes the badges as the step's labels, so a label then goes through `ax`, as do overlay numbers and named elements.
- **Following a moved element.** The spec accepts a handle whose frame or title still matches. As built, a changed frame is accepted only when no other element the step chose among has the same role and title (`ClickCheck.mayFollowMove`); otherwise the frame must be unchanged, so one of several "Reply" buttons is never taken for another.
- **Visible part of a frame.** The walk (since NH-193) keeps only the part of an element's frame that shows. A recheck takes a full frame that holds the walked one as the same, unmoved element and aims at the walked (visible) part (`ClickCheck.isUnmoved`, `ClickCheck.visibleFrame`); a moved element is aimed at its new frame clipped to its window, and one with nothing left in its window counts as covered.
- **When a covered element is pressed.** The spec presses a covered element with a press action on a plain left single click. As built, also only when its app is in front, the cover is from that same app (a new `ElementRecheck.Hit.otherApp` fails), and its live title equals the title the step chose it by (`ElementRecheck.title`), so the press guard judged the element that is pressed; `ClickCheck.choose` takes that `title`.
- **The aim after a key press.** The spec clears the aim after a command or control shortcut. As built, every `pressKey` clears it (Return in a launcher, an option-space hotkey can bring another app forward too).
- **Return and Tab inside typed text.** A piece containing a Return or Tab may move the focus on purpose, so the focused element is read anew after it (the app check stays).
- **Own-input log.** `OwnInput.record(_:now:)` with `OwnPost` records posts. A mouse-button up is not recorded (the clock read is time since the last down), so a drag or held click is never taken for the user's. agent-desktop actions that can post input (`ActionExecutor.act(_:_:)` around every `harness.act`; waits, window, clipboard and app commands are not covered, so the watch keeps seeing input during them) record an open span while they run and its end with the pointer's new place, so input agent-desktop posts from its own process is NoHands's.
- **Takeover stop.** Before stopping the task, a takeover lets go of a mouse button a step left held, as a spoken stop does.
- **Cancel during a glide** ends the step `cancelled` instead of "couldn't post input event".
- `UserTakeover.detect(_:own:start:)` takes a `TakeoverStart` (the watch's start time and pointer).
