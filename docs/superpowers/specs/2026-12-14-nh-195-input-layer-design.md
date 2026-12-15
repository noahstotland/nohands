# NH-195: Make synthesized input follow the keyboard layout, the focus and the user

**Date:** 2026-12-14
**Status:** Shipped
**Ticket:** [NH-195](https://github.com/noahstotland/nohands/issues/195)
**Shipped:** in PR #197, with differences: [as-built](../as-built/2026-12-14-nh-195-input-layer.md)

## Goal

Synthesized input can press the wrong shortcut on a non-US keyboard, type into the wrong app, click where an element used to be, and keeps going while the user is using the mouse. This change makes the input layer:

- send each key as the virtual key that produces its character on the active layout,
- stop a task when the user's own hardware input shows up, without any event tap,
- stop typing when the app in front changes under it,
- re-check a numbered or named click's element at the moment it acts,
- scroll the focused window, and
- show the user what the pointer is doing.

## What gets built

### Core (pure, unit tested)

1. **`NoHandsCore/KeyLayout.swift`**: `Key.character` (the character a key types on a US layout, nil for keys with no character such as Return, arrows or F-keys) and `KeyLayout`, a table of what each virtual key code types on a layout in three layers (`plain`, `shift`, `command`). `KeyLayout.stroke(for: Key, modifiers: Set<Modifier>) -> KeyStroke` returns the key code to post and any modifier to add:
   - a key with no character always uses its ANSI code (`Key.keyCode`): those keys sit in the same place on every layout;
   - a chord with command, control or option is a shortcut: the code whose command layer (only when command is held) or plain layer types the character, else the ANSI position (on AZERTY, command-1 is command plus the `&`/`1` key, as people press it);
   - a key with no modifiers is typed: the plain layer, then the shift layer (adding shift), then the ANSI code;
   - with several codes typing the same character (the numeric keypad), the ANSI code wins when it is one of them, else the lowest code.
   - `KeyLayout.ansi` (an empty table) maps every key to `Key.keyCode`, so behaviour is unchanged when the layout cannot be read.
2. **`NoHandsCore/UserTakeover.swift`**: the takeover decision. `InputKind` (`key`, `button`, `scroll`), `OwnInput` (when the app last posted each kind, on the system uptime clock, and where and when it last put the pointer), `TakeoverSample` (one poll: now, seconds since the last hardware event of each kind, the pointer) and `UserTakeover.detect(_:own:start:) -> TakeoverReason?` (`key`, `button`, `scroll`, `pointer`):
   - an event counts only if it happened after the watch started;
   - an event that happened from 0.05 s before to `ownWindow` (0.25 s) after the app's last post of the same kind is the app's own and is ignored; any other is the user's;
   - the pointer counts when it is more than `pointerSlack` (10 pt) from where it is expected (where the app last put it, or where it was when the watch started) and the app has not moved it in the last `ownWindow`.
   - It reads no key codes and no content: only the per-kind ages and the pointer position.
   - `UserTakeover.tookOver` is the row text, "you took over".
3. **`NoHandsCore/InputChecks.swift`**:
   - `FocusSnapshot` (front app pid and name, an opaque token for the focused element) and `FocusCheck.failure(aimed:now:checkElement:) -> String?`: a different known pid fails with `"<app> is in front now"`; with `checkElement`, a different known element token fails with `"the focus moved"`; anything unknown lets typing go on (the Accessibility read can fail, and that alone must not block typing).
   - `ElementRecheck` (the element's live frame, nil when it is gone; what a hit test at its click point found: `target` (the element or one inside it), `ancestor`, `other`, `unknown`; whether it has a press action) and `ClickCheck.choose(_:button:count:screens:) -> ClickChoice` (`click(point)`, `press`, `fail(message)`):
     - gone: fail with `ActionExecutor.elementChanged`'s text, "element changed, look again";
     - live frame entirely off every screen, or a hit on something else: covered. A plain left single click with a press action uses `press`; anything else fails "element covered, look again";
     - `target`, `ancestor` (the accessibility tree is coarser there; nothing from another branch is on top) or `unknown` (the app did not answer, or the hit landed on NoHands's own overlay): `click` at the live frame's click point (so a moved element is clicked where it is now).
   - `ScrollAim.point(pointer:window:) -> CGPoint?`: the focused window's centre when the pointer is outside that window, nil otherwise.
   - `PointerGlide.path(from:to:durationMs:stepMs:) -> [CGPoint]`: an eased path that ends exactly on the target; one point (the target) when the duration is 0, the start is unknown or the distance is under a point.
4. **`AppConfig`** gets two keys (additive edit to a file outside the ticket's list, required by the ticket's config docs):
   - `pointerGlideMs` (default `100`, clamped 0 to 300; `0` jumps as before),
   - `stopOnUserInput` (default `true`; lenient: a non-bool keeps the default).

### Mac

5. **`InputSynthesizer.swift`**:
   - `press`, `type`'s key segments and `pressHardwareArrow` take their key code from `KeyLayoutStore.shared.layout().stroke(...)` and add its modifier.
   - Every post records into an `OwnInput` log (key, button, scroll times; pointer position and time), read with a new `InputSynthesizing.ownInput()` (default: empty).
   - New protocol requirements with defaults so fakes keep working: `glide(to:durationMs:) async throws` (default: `moveMouse`) and `visibleClick(at:button:count:glideMs:holdMs:) async throws` (default: `click`). The real synthesizer posts the `PointerGlide` path with `Task.sleep` between steps (the main actor is not blocked) and holds each press `holdMs` (30 ms) between down and up.
6. **`InputSynthesizer+Layout.swift`**: `KeyLayoutStore` reads the current layout with `TISCopyCurrentKeyboardLayoutInputSource` and `UCKeyTranslate` (codes 0 to 127, plain, shift and command layers, dead keys off), only on the main thread, caches it behind a lock, and drops the cache on `kTISNotifySelectedKeyboardInputSourceChanged` (distributed notification) so the next key press reads the new layout. Off the main thread, or when the layout has no Unicode data, it answers `KeyLayout.ansi`.
7. **`AXActions.swift`** (a new extension on `AXQuery`; `AXQuery.swift` is not edited):
   - `focusSnapshot()`: the frontmost app's pid and name and `CFHash` of its focused element.
   - `recheck(_:screens:) -> ElementRecheck?`: finds the element a walk returned by its id, accepts it only when its role matches and its frame or title still matches (an id from another walk is refused: nil), re-reads its frame, hit-tests the click point with `AXUIElementCopyElementAtPosition` and relates the hit to the element by walking parents (a hit in NoHands's own process is `unknown`). Elements from agent-desktop (with a `ref`) are never rechecked here.
   - `pressElement(_:) -> Bool`: `AXPress` on the same verified element.
   - All three join `ElementProviding` with defaults (`FocusSnapshot` with no pid, nil, false) so other providers and fakes are unchanged.
8. **`ActionExecutor.swift`**:
   - **Focus.** `execute` takes a `FocusSnapshot` (the aim) when it starts. Before a keyboard action (`typeText`, `pressKey`, `search`, `searchSite`, `goToTab`, `editText`, `rewriteText`, `media`) the front app is checked against the aim. An action that may change the front app on purpose (a click, opening an app, file or address, a system command, an agent-desktop action, a tab or window action, moving a window, a mouse press or release, and a shortcut with command or control) clears the aim, and the next keyboard action takes a new one instead of checking. `typeText` types in pieces of up to 60 UTF-16 units; before each piece after the first it checks the front app and the focused element against the ones it started with, and checks for cancellation, yielding to the main actor in between. A failed check ends the step with `FocusCheck`'s text and types nothing more.
   - **Clicks.** For a click on a label, an overlay number or a named element, the element behind the resolved point is found (the candidate whose click point is that point) and rechecked through `ax`, then `mediaAX` (the task loop's own walker, whose ids the labels carry). `ClickCheck.choose` decides: click at the live point, `pressElement` (after the press guard reads the element's title), or fail. With no recheck (a grid cell, a point, the cursor, an agent-desktop element) the click goes where it does today.
   - **What the user sees.** Before a synthesized click the overlay marks the point with a ring and the pointer glides there over `pointerGlideMs`; each press is held 30 ms. A `moveCursor` and the spoken find's pointer move glide too.
   - **Scroll.** When `ScrollAim.point` gives a point, the pointer glides there first, then the scroll posts.
   - **Takeover.** `watchingForTakeover(row:text:stop:_:)` runs a task's body while a `UserTakeoverWatch` polls every 50 ms. On a takeover it calls `stop` once; after the body returns the row is reported as `.stopped("you took over")` and the public log gets the reason (the kind only). With `stopOnUserInput` off, or no hardware reader injected (tests, the CLI), the body just runs.
9. **`UserTakeover.swift`** (Mac): `HardwareInputReading` and `HIDInputReader`, which reads `CGEventSource.secondsSinceLastEventType(.hidSystemState, ...)` for key down and flags changed, the three mouse-down types, and scroll wheel, plus the pointer position. `UserTakeoverWatch` runs the poll on the main actor and feeds samples to `UserTakeover.detect`. No event tap, no key codes, no content.
10. **`OverlayController.swift`**: `markClick(at:)` shows a ring (a small click-through panel) at a CG point that fades out after about 0.4 s. `OverlayPresenting` gets it with a no-op default.
11. **Wiring**: `AppDelegate` passes `hardware: HIDInputReader()` to the executor. `VoicePipeline.runTask` wraps its one `runner.run(...)` call in `executor.watchingForTakeover(...)`; nothing else in that file changes.

## Calls I made

- **The ticket wins over the brief on press actions.** The brief says to prefer an element's press action; the ticket says to use it only when the element is covered or gone. `AXPress` is a plain left click and some apps act differently on it, so a verified point is clicked as today and `AXPress` is the fallback for a covered element (plain left single clicks only). A gone element cannot be pressed, so it fails and the loop reads the screen again.
- **A hit on an ancestor of the element clicks.** The accessibility tree is coarse in places (web views), and a hit-test that lands on a container of the element means nothing from another branch is on top. Only a hit in another branch counts as covered, so clicks that work today keep working.
- **Element handles come from the walker's id map, verified.** The executor and the task loop use different `AXQuery` instances and each walk replaces the id map, so a handle is accepted only when its role and its frame or title still match. When neither instance has a verified handle the click behaves as today.
- **The aimed app is the one in front when a step starts acting**, not the one the observation saw: the observation is taken by `TaskRunner`, outside this ticket. App-changing actions clear the aim instead of re-reading it at once, because an app launched by a click or brought up by command-tab arrives a moment later and an immediate re-read would fail the next keystroke wrongly.
- **The focused element is checked only between pieces of one typed text.** A click before typing changes the focus on purpose, so the element is not compared across actions.
- **Own events are told apart by time per kind**, not by event source: `.hidSystemState` may or may not count posted events, and the rule works either way. A real key press inside 0.25 s of a posted one can be missed; real clicks, scrolls and pointer moves during typing are still seen.
- **Takeover watches multi-step tasks only** (the `TaskRunner` run in `VoicePipeline`). A spoken one-shot command is over in a moment, and the CLI has no takeover.
- **Two config keys**, `pointerGlideMs` (0 to 300) and `stopOnUserInput`, and nothing for the ring, the hold gap or the poll interval.
- **The glide happens in an async protocol method** so the main actor turns between steps and the ring can draw during the glide; the existing synchronous `moveMouse` and `click` stay for drags and other callers.
- **The search box click, drags and agent-desktop clicks are unchanged** (no glide, no ring): the ticket's scope is numbered or named clicks, `moveCursor` and scroll.
- **Layout lookup for shortcuts never adds shift**; for unmodified keys it may (a slash on AZERTY needs shift). Option-only chords are treated as shortcuts.

## Testing

Table-driven Swift Testing suites, one per rule:

- `KeyLayoutTests`: ANSI, AZERTY, Dvorak and Dvorak-QWERTY-command fakes; letters, digits, punctuation, keys with no character, keypad duplicates.
- `UserTakeoverTests`: each kind before and after the start, inside and outside the own window, pointer within and beyond the slack, during and after the app's own move.
- `InputChecksTests`: `FocusCheck` (same, app changed, element changed, unknowns), `ClickCheck` (moved, covered with and without a press action, right click covered, gone, off screen, ancestor, unknown), `ScrollAim`, `PointerGlide`.
- `AppConfigTests`: defaults and clamping of the two new keys.
- One `ActionExecutorTests` case: typing stops between pieces when the front app changes.

`scripts/test.sh` runs with no permissions. Live checks (a real keyboard layout, a moving pointer, the ring, a real takeover, a covered element) need a live Mac and are listed in the PR as not run.
